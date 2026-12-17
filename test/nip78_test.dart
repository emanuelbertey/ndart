/// Test NIP-78 por WebSocket: datos de app 30078 (direccionable,
/// tag d = app/contexto, reemplaza) y 78 (varios, agrupados por
/// tag) solo entran y se sirven con el dueño autenticado
/// (NIP-42): publicar sin auth o como otro = OK auth-required;
/// REQ/COUNT/NEG-OPEN pidiendo 78/30078 sin auth = auth-required;
/// autenticado como otro no se sirve ni se cuenta nada ajeno,
/// tampoco en filtros amplios ni en vivo. Rechazos: 30078 sin
/// d / d vacío / dos d. NIP-11 declara 78 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

Future<List<dynamic>> contar(
    ClienteWs c, String id, Map<String, dynamic> filtro) async {
  c.enviar(['COUNT', id, filtro]);
  var m = await c.siguiente();
  if (m[0] == 'AUTH') m = await c.siguiente();
  return m;
}

void main() {
  test('NIP-78: datos de app 78/30078 solo para su dueño', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cAnon = await rt.conectar();

    final ajustes = Event.create(ana,
        kind: 30078,
        content: jsonEncode({'tema': 'oscuro'}),
        tags: [
          ['d', 'miapp:ajustes']
        ],
        createdAt: ahora);

    // 1) Sin auth no entra, no se pide, no se cuenta, no se
    // reconcilia: todo auth-required con desafío.
    var ok = await publicar(cAna, ajustes);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));
    expect(ok[3], contains('NIP-78'));
    print('publicar sin auth: $ok');

    var r = await pedir(cAnon, 'q-anon', {
      'kinds': [30078]
    });
    expect(r.eventos, isEmpty);
    expect(r.eose[0], 'CLOSED');
    expect(r.eose[2], contains('auth-required'));

    final cerrado = await contar(cAnon, 'c-anon', {
      'kinds': [78, 30078]
    });
    expect(cerrado[0], 'CLOSED');
    expect(cerrado[2], contains('auth-required'));

    cAnon.enviar([
      'NEG-OPEN',
      'neg-anon',
      {
        'kinds': [30078]
      },
      '61'
    ]);
    var m = await cAnon.siguiente();
    if (m[0] == 'AUTH') m = await cAnon.siguiente();
    expect(m[0], 'NEG-ERR');
    expect(m[2], contains('auth-required'));
    print('NEG-OPEN sin auth: $m');

    // 2) Dueña autenticada: 30078 entra, se actualiza y
    // reemplaza; dos 78 del mismo grupo coexisten.
    await autenticar(cAna, ana);
    expect((await publicar(cAna, ajustes))[2], isTrue);
    final ajustes2 = Event.create(ana,
        kind: 30078,
        content: jsonEncode({'tema': 'claro'}),
        tags: [
          ['d', 'miapp:ajustes']
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, ajustes2))[2], isTrue);
    final notas = [
      for (var i = 0; i < 2; i++)
        Event.create(ana,
            kind: 78,
            content: 'dato $i',
            tags: [
              ['d', 'miapp:notas']
            ],
            createdAt: ahora + 2 + i),
    ];
    for (final n in notas) {
      expect((await publicar(cAna, n))[2], isTrue);
    }

    r = await pedir(cAna, 'q-ana', {
      'kinds': [78, 30078],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {ajustes2.id, notas[0].id, notas[1].id});
    r = await pedir(cAna, 'q-d', {
      'kinds': [30078],
      '#d': ['miapp:ajustes']
    });
    expect(r.eventos.map((e) => e['id']), [ajustes2.id]);
    print('dueña ve: 30078 vigente + 2x78, por #d 1');

    // 3) Otro autenticado: no se le sirve ni se le cuenta lo
    // ajeno, ni pidiéndolo por autor ni en filtro amplio.
    await autenticar(cBeto, beto);
    r = await pedir(cBeto, 'q-beto', {
      'kinds': [78, 30078],
      'authors': [ana.publicKey]
    });
    expect(r.eventos, isEmpty);
    expect(r.eose[0], 'EOSE');
    r = await pedir(cBeto, 'q-amplio', {
      'authors': [ana.publicKey]
    });
    expect(r.eventos, isEmpty);
    final cuenta = await contar(cBeto, 'c-beto', {
      'kinds': [78, 30078]
    });
    expect(cuenta[0], 'COUNT');
    expect(cuenta[2]['count'], 0);
    final cuentaAna = await contar(cAna, 'c-ana', {
      'kinds': [78, 30078]
    });
    expect(cuentaAna[2]['count'], 3);
    print('COUNT beto=0 ana=3');

    // 4) En vivo tampoco: Beto suscripto a 78/1 no recibe el
    // 78 nuevo de Ana, sí la nota pública que sigue.
    cBeto.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [78, 1]
      }
    ]);
    // EOSE con pista auth posible: lo guardado de Ana es 78/30078
    // y quedó oculto para Beto.
    expect((await cBeto.siguiente())[0], 'EOSE');
    final nota78 = Event.create(ana,
        kind: 78,
        content: 'dato vivo',
        tags: [
          ['d', 'miapp:notas']
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAna, nota78))[2], isTrue);
    final publica = Event.create(ana,
        kind: 1, content: 'hola a todos', createdAt: ahora + 11);
    expect((await publicar(cAna, publica))[2], isTrue);
    m = await cBeto.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], publica.id);
    print('en vivo beto solo recibió la nota pública');
    cBeto.enviar(['CLOSE', 'vivo']);

    // 5) Autenticado como otro tampoco publica lo ajeno.
    final ajeno =
        Event.create(ana, kind: 78, content: 'robado', createdAt: ahora + 12);
    ok = await publicar(cBeto, ajeno);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));

    // 6) 30078 mal formado: sin d, d vacío, dos d.
    final invalidos = <(String, List<List<String>>)>[
      ('sin d', []),
      (
        'd vacío',
        [
          ['d', '']
        ]
      ),
      (
        'dos d',
        [
          ['d', 'a'],
          ['d', 'b']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final ev = Event.create(ana,
          kind: 30078,
          content: '{}',
          tags: invalidos[i].$2,
          createdAt: ahora + 20 + i);
      ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: invalidos[i].$1);
      expect(ok[3], contains('NIP-78'), reason: invalidos[i].$1);
      print('rechazo ${invalidos[i].$1}: ${ok[3]}');
    }

    // Lo válido sigue: 30078 vigente + 3x78 de Ana.
    r = await pedir(cAna, 'q-final', {
      'kinds': [78, 30078]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {ajustes2.id, notas[0].id, notas[1].id, nota78.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(78));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
