/// Test NIP-04 por WebSocket: DM cifrado legacy kind 4.
///
/// La spec está deprecada en favor de NIP-17, pero su aviso de
/// seguridad pide relays con AUTH que restrinjan quién baja los
/// kind 4: acá se guarda y solo se sirve a autor/destinatario
/// autenticados (NIP-42) —en vivo, REQ, COUNT y NEG—, pedirlo
/// sin auth es auth-required y el filtro amplio anónimo no lo ve
/// (EOSE con pista `auth` NIP-67). Un espía autenticado como
/// tercero tampoco. Entra el evento kind 4 real de ejemplo de
/// rust-nostr (el mismo de interop_test) y un DM a uno mismo.
/// Rechazos sin guardar: content en claro, sin `?iv=`, iv corto,
/// cifrado no múltiplo de 16, base64 no canónico, sin `p`, dos
/// `p`, `p` no hex, hint http, dos `e`, `e` no hex y tags que
/// filtran (`t`, `subject`). NIP-11 declara 4 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-04: kind 4 solo para autor/destinatario auth', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final espia = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cEspia = await rt.conectar();
    final cCurioso = await rt.conectar();

    // Payload con forma NIP-04: cifrado 32 bytes + iv 16, b64
    // canónico. El relay no descifra: la forma es lo que valida.
    String payload(int semilla) => '${base64.encode(List.filled(32, semilla))}'
        '?iv=${base64.encode(List.filled(16, semilla + 1))}';

    // Pedir kind 4 sin autenticar: AUTH + CLOSED auth-required
    // en REQ, COUNT y NEG-OPEN.
    cCurioso.enviar([
      'REQ',
      'sin-auth',
      {
        'kinds': [4]
      }
    ]);
    expect((await cCurioso.siguiente())[0], 'AUTH');
    var m = await cCurioso.siguiente();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));
    cCurioso.enviar([
      'COUNT',
      'c1',
      {
        'kinds': [4]
      }
    ]);
    expect((await cCurioso.siguiente())[0], 'AUTH');
    m = await cCurioso.siguiente();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));
    cCurioso.enviar([
      'NEG-OPEN',
      'n1',
      {
        'kinds': [4]
      },
      '61'
    ]);
    expect((await cCurioso.siguiente())[0], 'AUTH');
    m = await cCurioso.siguiente();
    expect(m[0], 'NEG-ERR');
    expect(m[2], contains('auth-required'));
    print('REQ/COUNT/NEG kind 4 sin auth: auth-required');

    // Curioso amplio sin auth y espía autenticado como tercero
    // escuchan kind 4 + notas: ninguno debe recibir el DM.
    cCurioso.enviar(['REQ', 'amplio', <String, dynamic>{}]);
    expect((await cCurioso.siguiente())[0], 'EOSE');
    await autenticar(cEspia, espia);
    cEspia.enviar([
      'REQ',
      'espia',
      {
        'kinds': [4, 1]
      }
    ]);
    expect((await cEspia.siguiente())[0], 'EOSE');

    // Ana (autora) y Beto (destinatario) autenticados escuchan.
    await autenticar(cAna, ana);
    cAna.enviar([
      'REQ',
      'ana',
      {
        'kinds': [4]
      }
    ]);
    expect((await cAna.siguiente())[0], 'EOSE');
    await autenticar(cBeto, beto);
    cBeto.enviar([
      'REQ',
      'beto',
      {
        'kinds': [4]
      }
    ]);
    expect((await cBeto.siguiente())[0], 'EOSE');

    // DM ana -> beto, y respuesta beto -> ana con e anterior.
    final dm1 = Event.create(ana,
        kind: 4,
        content: payload(7),
        tags: [
          ['p', beto.publicKey, 'wss://relay.example.com']
        ],
        createdAt: ahora);
    expect((await publicar(cAna, dm1))[2], isTrue);
    m = await cBeto.siguiente();
    expect(m[2]['id'], dm1.id, reason: 'destinatario auth lo recibe en vivo');
    m = await cAna.siguiente();
    expect(m[2]['id'], dm1.id, reason: 'autora auth también');
    final dm2 = Event.create(beto,
        kind: 4,
        content: payload(9),
        tags: [
          ['p', ana.publicKey],
          ['e', dm1.id]
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, dm2))[2], isTrue);
    m = await cAna.siguiente();
    expect(m[2]['id'], dm2.id);
    m = await cBeto.siguiente();
    expect(m[2]['id'], dm2.id);
    print('DM ida y vuelta solo entre autora y destinatario');

    // Nota marcador: si el DM se filtró al espía/curioso,
    // llegaría antes que la nota en su cola.
    final marcador =
        Event.create(ana, kind: 1, content: 'marcador', createdAt: ahora + 2);
    expect((await publicar(cAna, marcador))[2], isTrue);
    m = await cEspia.siguiente();
    expect(m[2]['id'], marcador.id, reason: 'espía no ve el kind 4');
    m = await cCurioso.siguiente();
    expect(m[2]['id'], marcador.id, reason: 'curioso no ve el kind 4');

    // Guardado: Beto baja los suyos, Ana los suyos, el espía
    // autenticado no baja ninguno y el curioso amplio solo ve
    // la nota, sin pista auth (REQ amplio, ver nip67).
    var r = await pedir(cBeto, 'b1', {
      'kinds': [4],
      '#p': [beto.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [dm1.id]);
    r = await pedir(cAna, 'a1', {
      'kinds': [4],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [dm1.id]);
    r = await pedir(cEspia, 'e1', {
      'kinds': [4]
    });
    expect(r.eventos, isEmpty, reason: 'tercero auth no baja DM ajenos');
    r = await pedir(cCurioso, 'cur1', <String, dynamic>{});
    expect(r.eventos.map((e) => e['id']), [marcador.id]);
    expect(r.eose[2], isNot(contains('auth')),
        reason: 'REQ amplio sin desafio ni pista auth (auditoria)');
    print('REQ guardado: solo autora/destinatario; EOSE auth');

    // COUNT autenticado: Beto cuenta el suyo, espía cero.
    Future<int> contar(dynamic c, String id) async {
      c.enviar([
        'COUNT',
        id,
        {
          'kinds': [4]
        }
      ]);
      final resp = await c.siguiente();
      expect(resp[0], 'COUNT');
      return (resp[2] as Map)['count'] as int;
    }

    expect(await contar(cBeto, 'cb'), 2, reason: 'dm1 recibido + dm2 propio');
    expect(await contar(cEspia, 'ce'), 0);

    // Event kind 4 real de ejemplo (rust-nostr, interop_test):
    // entra sin auth al publicar y queda guardado tras el portón.
    final ejemplo = Event(
      id: '2be17aa3031bdcb006f0fce80c146dea9c1c0268b0af2398bb673365c6444d45',
      pubkey:
          'f86c44a2de95d9149b51c6a29afeabba264c18e2fa7c49de93424a0c56947785',
      createdAt: 1640839235,
      kind: 4,
      tags: const [
        [
          'p',
          '13adc511de7e1cfcf1c6b7f6365fb5a03442d7bcacf565ea57fa7770912c023d'
        ],
      ],
      content: 'uRuvYr585B80L6rSJiHocw==?iv=oh6LVqdsYYol3JfFnXTbPA==',
      sig:
          'a5d9290ef9659083c490b303eb7ee41356d8778ff19f2f91776c8dc4443388a64ffcf336e61af4c25c05ac3ae952d1ced889ed655b67790891222aaa15b99fdd',
    );
    expect((await publicar(cCurioso, ejemplo))[2], isTrue,
        reason: 'kind 4 real de otro cliente entra');
    expect(await contar(cEspia, 'ce2'), 0,
        reason: 'y sigue tras el portón para terceros');

    // DM a uno mismo (nota legacy): válido, solo lo ve Ana.
    final propio = Event.create(ana,
        kind: 4,
        content: payload(11),
        tags: [
          ['p', ana.publicKey]
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, propio))[2], isTrue);
    m = await cAna.siguiente();
    expect(m[2]['id'], propio.id);

    // Rechazos: forma inválida no entra ni se guarda.
    final invalidos = <(String, String, List<List<String>>)>[
      (
        'content en claro',
        'hola beto',
        [
          ['p', beto.publicKey]
        ]
      ),
      (
        'sin iv',
        base64.encode(List.filled(32, 1)),
        [
          ['p', beto.publicKey]
        ]
      ),
      (
        'iv corto',
        '${base64.encode(List.filled(32, 1))}'
            '?iv=${base64.encode(List.filled(8, 2))}',
        [
          ['p', beto.publicKey]
        ]
      ),
      (
        'cifrado no múltiplo de 16',
        '${base64.encode(List.filled(20, 1))}'
            '?iv=${base64.encode(List.filled(16, 2))}',
        [
          ['p', beto.publicKey]
        ]
      ),
      (
        'base64 no canónico',
        '${base64.encode(List.filled(32, 1)).replaceAll('=', '')}'
            '?iv=${base64.encode(List.filled(16, 2))}',
        [
          ['p', beto.publicKey]
        ]
      ),
      ('sin p', payload(21), []),
      (
        'dos p',
        payload(22),
        [
          ['p', beto.publicKey],
          ['p', espia.publicKey]
        ]
      ),
      (
        'p no hex',
        payload(23),
        [
          ['p', 'beto']
        ]
      ),
      (
        'hint http',
        payload(24),
        [
          ['p', beto.publicKey, 'https://relay.example.com']
        ]
      ),
      (
        'dos e',
        payload(25),
        [
          ['p', beto.publicKey],
          ['e', dm1.id],
          ['e', dm2.id]
        ]
      ),
      (
        'e no hex',
        payload(26),
        [
          ['p', beto.publicKey],
          ['e', 'anterior']
        ]
      ),
      (
        'tag t que filtra',
        payload(27),
        [
          ['p', beto.publicKey],
          ['t', 'secreto']
        ]
      ),
      (
        'subject que filtra',
        payload(28),
        [
          ['p', beto.publicKey],
          ['subject', 'hola']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: 4, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-04'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }
    // Nada de lo rechazado quedó guardado para Beto.
    expect(await contar(cBeto, 'cb2'), 2);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(4));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
