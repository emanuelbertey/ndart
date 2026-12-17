/// Test NIP-46 por WebSocket: firma remota kind 24133.
///
/// Cliente (clave descartable) y firmante se hablan cifrado
/// NIP-44 de verdad: `connect` y `sign_event` van, `ack` y el
/// evento firmado vuelven, y cada lado descifra lo suyo. El
/// relay solo rutea: difunde en vivo únicamente al destinatario
/// autenticado (NIP-42) —un espía autenticado como tercero y un
/// suscripto amplio sin autenticar no reciben nada, probado con
/// una nota marcador que llega después— y no guarda el efímero
/// (REQ posterior vacío, COUNT 0). Pedir 24133 sin auth es
/// auth-required en REQ y COUNT. Rechazos sin difundir: content
/// en texto plano o NIP-44 de mentira, sin `p`, dos `p`, `p` no
/// hex, `p` al propio autor, hint http y tag `e` que filtra.
/// NIP-11 declara 46 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-46: firma remota 24133 solo al destinatario auth', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final cliente = NostrKeys.generate(); // clave descartable
    final firmante = NostrKeys.generate(); // bunker
    final espia = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cCliente = await rt.conectar();
    final cFirmante = await rt.conectar();
    final cEspia = await rt.conectar();
    final cCurioso = await rt.conectar();

    String cifrar(NostrKeys de, NostrKeys para, Object pedido) =>
        cifrarParaNip44(jsonEncode(pedido), de.privateKey, para.publicKey);
    Map<String, dynamic> descifrar(
            NostrKeys yo, NostrKeys otro, String payload) =>
        jsonDecode(descifrarDeNip44(payload, yo.privateKey, otro.publicKey))
            as Map<String, dynamic>;

    // Pedir 24133 sin autenticar: AUTH + CLOSED auth-required.
    cCurioso.enviar([
      'REQ',
      'sin-auth',
      {
        'kinds': [24133]
      }
    ]);
    expect((await cCurioso.siguiente())[0], 'AUTH');
    var m = await cCurioso.siguiente();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));
    // COUNT sin auth, igual.
    cCurioso.enviar([
      'COUNT',
      'c1',
      {
        'kinds': [24133]
      }
    ]);
    expect((await cCurioso.siguiente())[0], 'AUTH');
    m = await cCurioso.siguiente();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));

    // El curioso se suscribe amplio (sin kinds) y el espía se
    // autentica como tercero y pide 24133 + notas: ninguno de
    // los dos es destinatario, ninguno debe recibir el 24133.
    cCurioso.enviar(['REQ', 'amplio', <String, dynamic>{}]);
    expect((await cCurioso.siguiente())[0], 'EOSE');
    await autenticar(cEspia, espia);
    cEspia.enviar([
      'REQ',
      'espia',
      {
        'kinds': [24133, 1]
      }
    ]);
    expect((await cEspia.siguiente())[0], 'EOSE');

    // Firmante y cliente se autentican y escuchan su 24133.
    await autenticar(cFirmante, firmante);
    cFirmante.enviar([
      'REQ',
      'firmante',
      {
        'kinds': [24133],
        '#p': [firmante.publicKey]
      }
    ]);
    expect((await cFirmante.siguiente())[0], 'EOSE');
    await autenticar(cCliente, cliente);
    cCliente.enviar([
      'REQ',
      'cliente',
      {
        'kinds': [24133],
        '#p': [cliente.publicKey]
      }
    ]);
    expect((await cCliente.siguiente())[0], 'EOSE');

    // connect: cliente -> firmante, cifrado NIP-44 de verdad.
    final connect = Event.create(cliente,
        kind: 24133,
        content: cifrar(cliente, firmante, {
          'id': 'req-1',
          'method': 'connect',
          'params': [firmante.publicKey, 'secreto-1', 'sign_event:1'],
        }),
        tags: [
          ['p', firmante.publicKey]
        ],
        createdAt: ahora);
    expect((await publicar(cCliente, connect))[2], isTrue);
    m = await cFirmante.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], connect.id);
    final pedido = descifrar(firmante, cliente, m[2]['content'] as String);
    expect(pedido['method'], 'connect');
    expect(pedido['id'], 'req-1');
    print('connect descifrado por el firmante: $pedido');

    // Nota marcador: si el 24133 se hubiera filtrado al espía o
    // al curioso, llegaría antes que la nota en su cola.
    final marcador = Event.create(cliente,
        kind: 1, content: 'marcador', createdAt: ahora + 1);
    expect((await publicar(cCliente, marcador))[2], isTrue);
    m = await cEspia.siguiente();
    expect(m[2]['id'], marcador.id, reason: 'espía no ve el 24133');
    m = await cCurioso.siguiente();
    expect(m[2]['id'], marcador.id, reason: 'curioso no ve el 24133');
    print('espía y curioso solo vieron la nota marcador');

    // ack: firmante -> cliente.
    final ack = Event.create(firmante,
        kind: 24133,
        content: cifrar(firmante, cliente, {'id': 'req-1', 'result': 'ack'}),
        tags: [
          ['p', cliente.publicKey]
        ],
        createdAt: ahora + 2);
    expect((await publicar(cFirmante, ack))[2], isTrue);
    m = await cCliente.siguiente();
    expect(m[2]['id'], ack.id);
    expect(descifrar(cliente, firmante, m[2]['content'] as String),
        {'id': 'req-1', 'result': 'ack'});

    // sign_event: el firmante firma la nota pedida y la devuelve
    // cifrada; el cliente la descifra y la publica como suya.
    final borrador = {
      'kind': 1,
      'content': 'firmado por el bunker',
      'tags': <List<String>>[],
      'created_at': ahora + 3,
    };
    final signEvent = Event.create(cliente,
        kind: 24133,
        content: cifrar(cliente, firmante, {
          'id': 'req-2',
          'method': 'sign_event',
          'params': [jsonEncode(borrador)],
        }),
        tags: [
          ['p', firmante.publicKey, 'wss://relay.example.com']
        ],
        createdAt: ahora + 3);
    expect((await publicar(cCliente, signEvent))[2], isTrue);
    m = await cFirmante.siguiente();
    expect(m[2]['id'], signEvent.id);
    final pedido2 = descifrar(firmante, cliente, m[2]['content'] as String);
    final aFirmar = jsonDecode((pedido2['params'] as List).single as String)
        as Map<String, dynamic>;
    final firmada = Event.create(firmante,
        kind: aFirmar['kind'] as int,
        content: aFirmar['content'] as String,
        createdAt: aFirmar['created_at'] as int);
    final respuesta = Event.create(firmante,
        kind: 24133,
        content: cifrar(firmante, cliente,
            {'id': 'req-2', 'result': jsonEncode(firmada.toJson())}),
        tags: [
          ['p', cliente.publicKey]
        ],
        createdAt: ahora + 4);
    expect((await publicar(cFirmante, respuesta))[2], isTrue);
    m = await cCliente.siguiente();
    final resultado = descifrar(cliente, firmante, m[2]['content'] as String);
    final recibida =
        jsonDecode(resultado['result'] as String) as Map<String, dynamic>;
    expect(recibida['id'], firmada.id);
    expect(recibida['pubkey'], firmante.publicKey);
    print('sign_event ida y vuelta, nota firmada ${firmada.id}');

    // Efímero: nada quedó guardado. REQ autenticado vacío y
    // COUNT autenticado en 0.
    final r = await pedir(cFirmante, 'despues', {
      'kinds': [24133]
    });
    expect(r.eventos, isEmpty, reason: '24133 no se guarda');
    cFirmante.enviar([
      'COUNT',
      'c2',
      {
        'kinds': [24133]
      }
    ]);
    m = await cFirmante.siguiente();
    expect(m[0], 'COUNT');
    expect((m[2] as Map)['count'], 0);
    print('REQ posterior vacío y COUNT 0: efímero no guardado');

    // Rechazos: forma inválida no entra ni se difunde (el
    // firmante no recibe ninguno; se prueba al final con otro
    // marcador... la suscripción del firmante es solo 24133, así
    // que basta que el próximo válido sea el que sigue).
    final payload = cifrar(
        cliente, firmante, {'id': 'x', 'method': 'ping', 'params': <String>[]});
    final invalidos = <(String, String, List<List<String>>)>[
      (
        'content en texto plano',
        '{"id":"x","method":"ping","params":[]}',
        [
          ['p', firmante.publicKey]
        ]
      ),
      (
        'content NIP-44 de mentira',
        'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        [
          ['p', firmante.publicKey]
        ]
      ),
      ('sin tag p', payload, []),
      (
        'dos tag p',
        payload,
        [
          ['p', firmante.publicKey],
          ['p', espia.publicKey]
        ]
      ),
      (
        'p no hex',
        payload,
        [
          ['p', 'no-es-una-pubkey']
        ]
      ),
      (
        'p al propio autor',
        payload,
        [
          ['p', cliente.publicKey]
        ]
      ),
      (
        'hint http',
        payload,
        [
          ['p', firmante.publicKey, 'https://relay.example.com']
        ]
      ),
      (
        'tag e que filtra',
        payload,
        [
          ['p', firmante.publicKey],
          ['e', marcador.id]
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Event.create(cliente,
          kind: 24133, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cCliente, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-46'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }
    // El próximo 24133 que recibe el firmante es este ping
    // válido: ninguno de los rechazados se difundió.
    final ping = Event.create(cliente,
        kind: 24133,
        content: payload,
        tags: [
          ['p', firmante.publicKey]
        ],
        createdAt: ahora + 30);
    expect((await publicar(cCliente, ping))[2], isTrue);
    m = await cFirmante.siguiente();
    expect(m[2]['id'], ping.id);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(46));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
