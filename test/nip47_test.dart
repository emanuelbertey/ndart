/// Test NIP-47 por WebSocket: Wallet Connect.
///
/// Info 13194 público reemplazable (capacidades + encryption +
/// extensions, edición pisa a la anterior); pedido 23194
/// `pay_invoice` cifrado NIP-44 de verdad al servicio, que lo
/// descifra y responde 23195 con tag `e` al pedido; pedido
/// legacy sin tag `encryption` con forma NIP-04; notificación
/// 23197 NIP-44. El relay solo rutea lo privado a su
/// destinatario autenticado (NIP-42) —espía autenticado como
/// tercero y curioso amplio sin autenticar no reciben nada,
/// probado con nota marcador— y no guarda los efímeros (REQ
/// posterior vacío, COUNT 0). Pedir 23194 sin auth es
/// auth-required en REQ y COUNT. Rechazos sin difundir ni
/// guardar: info con capacidad/esquema/extensión inválidos o
/// tag ajeno, pedido en texto plano, esquema que no coincide
/// con el payload, sin `p`, dos `p`, `p` al autor, tag `e` en
/// pedido, respuesta sin `e`, notificación 23196 declarada
/// NIP-44. NIP-11 declara 47 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-47: billetera 13194/23194/23195 solo al destinatario auth',
      () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final cliente = NostrKeys.generate(); // clave de conexión
    final servicio = NostrKeys.generate(); // wallet service
    final espia = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cCliente = await rt.conectar();
    final cServicio = await rt.conectar();
    final cEspia = await rt.conectar();
    final cCurioso = await rt.conectar();

    String cifrar(NostrKeys de, NostrKeys para, Object pedido) =>
        cifrarParaNip44(jsonEncode(pedido), de.privateKey, para.publicKey);
    Map<String, dynamic> descifrar(
            NostrKeys yo, NostrKeys otro, String payload) =>
        jsonDecode(descifrarDeNip44(payload, yo.privateKey, otro.publicKey))
            as Map<String, dynamic>;
    // Forma NIP-04 legacy: base64(cifrado múltiplo de 16)?iv=base64(16).
    final payloadNip04 =
        '${base64.encode(List.filled(32, 7))}?iv=${base64.encode(List.filled(16, 3))}';

    // Pedir 23194 sin autenticar: AUTH + CLOSED auth-required.
    cCurioso.enviar([
      'REQ',
      'sin-auth',
      {
        'kinds': [23194]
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
        'kinds': [23195]
      }
    ]);
    expect((await cCurioso.siguiente())[0], 'AUTH');
    m = await cCurioso.siguiente();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));

    // Curioso amplio sin auth y espía autenticado como tercero.
    cCurioso.enviar(['REQ', 'amplio', <String, dynamic>{}]);
    expect((await cCurioso.siguiente())[0], 'EOSE');
    await autenticar(cEspia, espia);
    cEspia.enviar([
      'REQ',
      'espia',
      {
        'kinds': [23194, 23195, 23197, 1]
      }
    ]);
    expect((await cEspia.siguiente())[0], 'EOSE');

    // Servicio y cliente se autentican y escuchan lo suyo.
    await autenticar(cServicio, servicio);
    cServicio.enviar([
      'REQ',
      'servicio',
      {
        'kinds': [23194],
        '#p': [servicio.publicKey]
      }
    ]);
    expect((await cServicio.siguiente())[0], 'EOSE');
    await autenticar(cCliente, cliente);
    cCliente.enviar([
      'REQ',
      'cliente',
      {
        'kinds': [23195, 23197],
        '#p': [cliente.publicKey]
      }
    ]);
    expect((await cCliente.siguiente())[0], 'EOSE');

    // Info 13194 del ejemplo de la spec, público: lo ve hasta
    // el curioso amplio, y la edición reemplaza a la anterior.
    final info = Event.create(servicio,
        kind: 13194,
        content: 'pay_invoice get_balance get_info make_invoice lookup_invoice',
        tags: [
          ['encryption', 'nip44_v2 nip04'],
          ['extensions', '02 03 04 06 07 08'],
        ],
        createdAt: ahora);
    expect((await publicar(cServicio, info))[2], isTrue);
    m = await cCurioso.siguiente();
    expect(m[2]['id'], info.id, reason: 'info es público');
    final info2 = Event.create(servicio,
        kind: 13194,
        content: 'pay_invoice get_balance notifications',
        tags: [
          ['encryption', 'nip44_v2'],
          ['notifications', 'payment_received payment_sent'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cServicio, info2))[2], isTrue);
    m = await cCurioso.siguiente();
    expect(m[2]['id'], info2.id);
    final rInfo = await pedir(cCurioso, 'info', {
      'kinds': [13194],
      'authors': [servicio.publicKey]
    });
    expect(rInfo.eventos.map((e) => e['id']), [info2.id],
        reason: '13194 reemplazable: solo la última');
    print('info 13194 público y reemplazado por la edición');

    // Pedido pay_invoice cifrado NIP-44 de verdad.
    final pedidoEv = Event.create(cliente,
        kind: 23194,
        content: cifrar(cliente, servicio, {
          'method': 'pay_invoice',
          'params': {'invoice': 'lnbc50n1...', 'amount': 5000},
        }),
        tags: [
          ['encryption', 'nip44_v2'],
          ['p', servicio.publicKey],
          ['expiration', '${ahora + 600}'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cCliente, pedidoEv))[2], isTrue);
    m = await cServicio.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], pedidoEv.id);
    final pedido = descifrar(servicio, cliente, m[2]['content'] as String);
    expect(pedido['method'], 'pay_invoice');
    expect((pedido['params'] as Map)['amount'], 5000);
    print('pay_invoice descifrado por el servicio: $pedido');

    // Marcador: si lo privado se filtró, llegaría antes.
    final marcador = Event.create(cliente,
        kind: 1, content: 'marcador', createdAt: ahora + 3);
    expect((await publicar(cCliente, marcador))[2], isTrue);
    m = await cEspia.siguiente();
    expect(m[2]['id'], marcador.id, reason: 'espía no ve el 23194');
    m = await cCurioso.siguiente();
    expect(m[2]['id'], marcador.id, reason: 'curioso no ve el 23194');

    // Respuesta 23195 con e al pedido, cifrada NIP-44.
    final respuestaEv = Event.create(servicio,
        kind: 23195,
        content: cifrar(servicio, cliente, {
          'result_type': 'pay_invoice',
          'error': null,
          'result': {'preimage': '0123456789abcdef', 'fees_paid': 12},
        }),
        tags: [
          ['p', cliente.publicKey],
          ['e', pedidoEv.id],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cServicio, respuestaEv))[2], isTrue);
    m = await cCliente.siguiente();
    expect(m[2]['id'], respuestaEv.id);
    final respuesta = descifrar(cliente, servicio, m[2]['content'] as String);
    expect(respuesta['result_type'], 'pay_invoice');
    expect((respuesta['result'] as Map)['fees_paid'], 12);
    print('respuesta descifrada por el cliente: $respuesta');

    // Pedido legacy sin tag encryption = NIP-04 por forma.
    final legacy = Event.create(cliente,
        kind: 23194,
        content: payloadNip04,
        tags: [
          ['p', servicio.publicKey]
        ],
        createdAt: ahora + 5);
    expect((await publicar(cCliente, legacy))[2], isTrue);
    m = await cServicio.siguiente();
    expect(m[2]['id'], legacy.id, reason: 'legacy NIP-04 llega');

    // Notificación 23197 NIP-44 al cliente.
    final notif = Event.create(servicio,
        kind: 23197,
        content: cifrar(servicio, cliente, {
          'notification_type': 'payment_received',
          'notification': {'amount': 5000},
        }),
        tags: [
          ['p', cliente.publicKey]
        ],
        createdAt: ahora + 6);
    expect((await publicar(cServicio, notif))[2], isTrue);
    m = await cCliente.siguiente();
    expect(m[2]['id'], notif.id);
    expect(
        descifrar(
            cliente, servicio, m[2]['content'] as String)['notification_type'],
        'payment_received');

    // Efímeros: nada privado quedó guardado.
    final r = await pedir(cServicio, 'despues', {
      'kinds': [23194, 23195, 23197]
    });
    expect(r.eventos, isEmpty, reason: '23194/23195/23197 no se guardan');
    cServicio.enviar([
      'COUNT',
      'c2',
      {
        'kinds': [23194]
      }
    ]);
    m = await cServicio.siguiente();
    expect(m[0], 'COUNT');
    expect((m[2] as Map)['count'], 0);
    print('REQ posterior vacío y COUNT 0: efímeros no guardados');

    // Rechazos: no entran ni se difunden ni pisan el info.
    final payload44 = cifrar(cliente, servicio,
        {'method': 'get_balance', 'params': <String, dynamic>{}});
    final invalidos = <(String, int, String, List<List<String>>)>[
      ('info capacidad con mayúscula', 13194, 'Pay_invoice', []),
      ('info capacidad repetida', 13194, 'pay_invoice pay_invoice', []),
      ('info sin capacidades', 13194, '', []),
      (
        'info esquema desconocido',
        13194,
        'pay_invoice',
        [
          ['encryption', 'nip44']
        ]
      ),
      (
        'info extensión no numérica',
        13194,
        'pay_invoice',
        [
          ['extensions', 'notificaciones']
        ]
      ),
      (
        'info tag ajeno',
        13194,
        'pay_invoice',
        [
          ['p', cliente.publicKey]
        ]
      ),
      (
        'pedido texto plano',
        23194,
        '{"method":"pay_invoice","params":{}}',
        [
          ['encryption', 'nip44_v2'],
          ['p', servicio.publicKey]
        ]
      ),
      (
        'pedido nip44 con payload nip04',
        23194,
        payloadNip04,
        [
          ['encryption', 'nip44_v2'],
          ['p', servicio.publicKey]
        ]
      ),
      (
        'pedido nip04 con payload nip44',
        23194,
        payload44,
        [
          ['encryption', 'nip04'],
          ['p', servicio.publicKey]
        ]
      ),
      (
        'pedido esquema doble',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2 nip04'],
          ['p', servicio.publicKey]
        ]
      ),
      (
        'pedido sin p',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2']
        ]
      ),
      (
        'pedido dos p',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', servicio.publicKey],
          ['p', espia.publicKey]
        ]
      ),
      (
        'pedido p al autor',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', cliente.publicKey]
        ]
      ),
      (
        'pedido con tag e',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', servicio.publicKey],
          ['e', marcador.id]
        ]
      ),
      (
        'respuesta sin e',
        23195,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', cliente.publicKey]
        ]
      ),
      (
        'notificación 23196 declarada nip44',
        23196,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', cliente.publicKey]
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final autor =
          kind == 13194 || kind == 23195 || kind == 23196 ? servicio : cliente;
      final ev = Event.create(autor,
          kind: kind, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(kind == 23194 ? cCliente : cServicio, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-47'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }
    // El info válido sigue siendo el último guardado y el
    // próximo pedido que recibe el servicio es este válido:
    // ningún rechazado se guardó ni se difundió.
    final rInfo2 = await pedir(cCurioso, 'info2', {
      'kinds': [13194],
      'authors': [servicio.publicKey]
    });
    expect(rInfo2.eventos.map((e) => e['id']), [info2.id]);
    final valido = Event.create(cliente,
        kind: 23194,
        content: payload44,
        tags: [
          ['encryption', 'nip44_v2'],
          ['p', servicio.publicKey]
        ],
        createdAt: ahora + 40);
    expect((await publicar(cCliente, valido))[2], isTrue);
    m = await cServicio.siguiente();
    expect(m[2]['id'], valido.id);

    final info11 = await rt.info11();
    print('supported_nips: ${info11['supported_nips']}');
    expect(info11['supported_nips'], contains(47));
    expect(info11['supported_nips'], contains(65));
    expect(info11['supported_nips'], contains(66));
  });
}
