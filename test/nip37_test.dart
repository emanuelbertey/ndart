/// Test NIP-37 por WebSocket: borrador 31234 (d + k requerido,
/// content NIP-44 a la propia pubkey, vacío = borrado, reemplaza
/// por d), checkpoint 1234 (a al 31234 propio) y relays privados
/// 10013 (lista cifrada, sin tags públicos) solo entran y se
/// sirven con el dueño autenticado (NIP-42): publicar/pedir/
/// contar/reconciliar sin auth = auth-required; otro autenticado
/// no ve ni cuenta nada ajeno, tampoco en filtros amplios ni en
/// vivo. Rechazos: sin d/k, k=31234, content en texto plano,
/// checkpoint ajeno/sin a, 10013 con tag relay público o sin
/// cifrar. NIP-11 declara 37 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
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
  test('NIP-37: borradores 31234/1234/10013 solo para su dueño', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cAnon = await rt.conectar();

    String cifrar(String texto) =>
        cifrarParaNip44(texto, ana.privateKey, ana.publicKey);
    final borradorJson = jsonEncode({
      'kind': 30023,
      'created_at': ahora,
      'tags': [
        ['d', 'mi-articulo'],
        ['title', 'Todavía no']
      ],
      'content': 'texto sin publicar',
    });
    final borrador = Event.create(ana,
        kind: 31234,
        content: cifrar(borradorJson),
        tags: [
          ['d', 'borrador-1'],
          ['k', '30023'],
          ['expiration', '${ahora + 90 * 24 * 3600}'],
        ],
        createdAt: ahora);

    // 1) Sin auth no entra, no se pide, no se cuenta, no se
    // reconcilia: todo auth-required con desafío.
    var ok = await publicar(cAna, borrador);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));
    expect(ok[3], contains('NIP-37'));
    print('publicar sin auth: $ok');

    var r = await pedir(cAnon, 'q-anon', {
      'kinds': [31234]
    });
    expect(r.eventos, isEmpty);
    expect(r.eose[0], 'CLOSED');
    expect(r.eose[2], contains('auth-required'));

    final cerrado = await contar(cAnon, 'c-anon', {
      'kinds': [31234, 1234, 10013]
    });
    expect(cerrado[0], 'CLOSED');
    expect(cerrado[2], contains('auth-required'));

    cAnon.enviar([
      'NEG-OPEN',
      'neg-anon',
      {
        'kinds': [31234]
      },
      '61'
    ]);
    var m = await cAnon.siguiente();
    if (m[0] == 'AUTH') m = await cAnon.siguiente();
    expect(m[0], 'NEG-ERR');
    expect(m[2], contains('auth-required'));
    print('NEG-OPEN sin auth: $m');

    // 2) Dueña autenticada: borrador + checkpoint + 10013
    // entran; lo servido descifra a lo que se cifró.
    await autenticar(cAna, ana);
    expect((await publicar(cAna, borrador))[2], isTrue);
    final checkpoint = Event.create(ana,
        kind: 1234,
        content: cifrar(borradorJson),
        tags: [
          ['a', '31234:${ana.publicKey}:borrador-1'],
          ['k', '30023'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, checkpoint))[2], isTrue);
    final privados = Event.create(ana,
        kind: 10013,
        content: cifrar(jsonEncode([
          ['relay', 'wss://privado.example.com']
        ])),
        createdAt: ahora + 2);
    expect((await publicar(cAna, privados))[2], isTrue);

    r = await pedir(cAna, 'q-ana', {
      'kinds': [31234, 1234, 10013],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {borrador.id, checkpoint.id, privados.id});
    final servido = r.eventos.firstWhere((e) => e['id'] == borrador.id);
    expect(
        descifrarDeNip44(
            servido['content'] as String, ana.privateKey, ana.publicKey),
        borradorJson);
    r = await pedir(cAna, 'q-k', {
      'kinds': [31234],
      '#k': ['30023']
    });
    expect(r.eventos.map((e) => e['id']), [borrador.id]);
    print('dueña ve 31234+1234+10013, descifra OK, por #k 1');

    // 3) Editar reemplaza por d; content vacío = borrado y
    // también reemplaza (la señal que lee el otro dispositivo).
    final editado = Event.create(ana,
        kind: 31234,
        content: cifrar('{"kind":30023,"content":"v2"}'),
        tags: [
          ['d', 'borrador-1'],
          ['k', '30023'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, editado))[2], isTrue);
    final borrado = Event.create(ana,
        kind: 31234,
        content: '',
        tags: [
          ['d', 'borrador-1'],
          ['k', '30023'],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAna, borrado))[2], isTrue);
    r = await pedir(cAna, 'q-borrado', {
      'kinds': [31234]
    });
    expect(r.eventos.map((e) => e['id']), [borrado.id]);
    expect(r.eventos.single['content'], '');
    print('edición y borrado (content vacío) reemplazan por d');

    // 4) Otro autenticado: no se le sirve ni se le cuenta lo
    // ajeno, ni pidiéndolo por autor ni en filtro amplio.
    await autenticar(cBeto, beto);
    r = await pedir(cBeto, 'q-beto', {
      'kinds': [31234, 1234, 10013],
      'authors': [ana.publicKey]
    });
    expect(r.eventos, isEmpty);
    expect(r.eose[0], 'EOSE');
    r = await pedir(cBeto, 'q-amplio', {
      'authors': [ana.publicKey]
    });
    expect(r.eventos, isEmpty);
    final cuenta = await contar(cBeto, 'c-beto', {
      'kinds': [31234, 1234, 10013]
    });
    expect(cuenta[0], 'COUNT');
    expect(cuenta[2]['count'], 0);
    final cuentaAna = await contar(cAna, 'c-ana', {
      'kinds': [31234, 1234, 10013]
    });
    expect(cuentaAna[2]['count'], 3);
    print('COUNT beto=0 ana=3');

    // 5) En vivo tampoco: Beto suscripto a 31234/1 no recibe
    // el borrador nuevo de Ana, sí la nota pública que sigue.
    cBeto.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [31234, 1]
      }
    ]);
    expect((await cBeto.siguiente())[0], 'EOSE');
    final vivo = Event.create(ana,
        kind: 31234,
        content: cifrar('{"kind":1,"content":"secreto"}'),
        tags: [
          ['d', 'borrador-2'],
          ['k', '1'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAna, vivo))[2], isTrue);
    final publica = Event.create(ana,
        kind: 1, content: 'hola a todos', createdAt: ahora + 11);
    expect((await publicar(cAna, publica))[2], isTrue);
    m = await cBeto.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], publica.id);
    print('en vivo beto solo recibió la nota pública');
    cBeto.enviar(['CLOSE', 'vivo']);

    // 6) Autenticado como otro tampoco publica lo ajeno.
    final ajeno = Event.create(ana,
        kind: 31234,
        content: cifrar('{}'),
        tags: [
          ['d', 'robado'],
          ['k', '1'],
        ],
        createdAt: ahora + 12);
    ok = await publicar(cBeto, ajeno);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));

    // 7) Forma inválida, aun autenticada: no entra ni se guarda.
    final invalidos = <(String, int, String, List<List<String>>)>[
      (
        '31234 sin d',
        31234,
        cifrar('{}'),
        [
          ['k', '1']
        ]
      ),
      (
        '31234 sin k',
        31234,
        cifrar('{}'),
        [
          ['d', 'x']
        ]
      ),
      (
        '31234 k de sí mismo',
        31234,
        cifrar('{}'),
        [
          ['d', 'x'],
          ['k', '31234']
        ]
      ),
      (
        '31234 k repetido',
        31234,
        cifrar('{}'),
        [
          ['d', 'x'],
          ['k', '1'],
          ['k', '1']
        ]
      ),
      (
        '31234 en texto plano',
        31234,
        borradorJson,
        [
          ['d', 'x'],
          ['k', '30023']
        ]
      ),
      ('1234 sin a', 1234, cifrar('{}'), []),
      (
        '1234 de borrador ajeno',
        1234,
        cifrar('{}'),
        [
          ['a', '31234:${beto.publicKey}:borrador-1']
        ]
      ),
      (
        '1234 a otro kind',
        1234,
        cifrar('{}'),
        [
          ['a', '30023:${ana.publicKey}:mi-articulo']
        ]
      ),
      (
        '1234 en texto plano',
        1234,
        borradorJson,
        [
          ['a', '31234:${ana.publicKey}:borrador-1']
        ]
      ),
      (
        '10013 con relay público',
        10013,
        cifrar('[["relay","wss://privado.example.com"]]'),
        [
          ['relay', 'wss://privado.example.com']
        ]
      ),
      (
        '10013 en texto plano',
        10013,
        '[["relay","wss://privado.example.com"]]',
        []
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 20 + i);
      ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-37'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Lo válido sigue: borrado + checkpoint + 10013 + vivo.
    r = await pedir(cAna, 'q-final', {
      'kinds': [31234, 1234, 10013]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {borrado.id, checkpoint.id, privados.id, vivo.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(37));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
