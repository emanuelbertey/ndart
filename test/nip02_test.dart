/// Test NIP-02 seguir / dejar de seguir por WebSocket: Ana publica
/// perfil kind 0 y notas kind 1; Beto se suscribe (REQ authors),
/// recibe historial y en vivo, publica kind 3 siguiendo a Ana;
/// después kind 3 nuevo sin Ana (reemplazable) + CLOSE, y la nota
/// siguiente de Ana ya no le llega en vivo. REQ kind 3 de Beto
/// devuelve solo la lista sin Ana.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-02: publicar, suscribirse y dejar de seguir', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();

    final perfil = Event.create(ana,
        kind: 0,
        content: jsonEncode({'name': 'ana', 'about': 'primera usuaria'}),
        createdAt: ahora);
    final nota1 = Event.create(ana,
        kind: 1, content: 'hola, soy ana', createdAt: ahora + 1);
    final nota2 = Event.create(ana,
        kind: 1, content: 'segunda nota de ana', createdAt: ahora + 2);
    for (final e in [perfil, nota1, nota2]) {
      expect((await publicar(cAna, e))[2], isTrue);
    }

    // Beto se suscribe a Ana: historial hasta EOSE, sub queda viva.
    cBeto.enviar([
      'REQ',
      'sigue-a',
      {
        'authors': [ana.publicKey],
        'kinds': [0, 1]
      }
    ]);
    final historial = <Map<String, dynamic>>[];
    while (true) {
      final m = await cBeto.siguiente();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      expect(m[1], 'sigue-a');
      historial.add((m[2] as Map).cast<String, dynamic>());
    }
    print('historial de Ana para Beto: '
        '${historial.map((e) => e['content']).toList()}');
    expect(historial.map((e) => e['id']), [nota2.id, nota1.id, perfil.id]);

    // Beto sigue a Ana: kind 3 con tag p.
    final sigue = Event.create(beto,
        kind: 3,
        content: '',
        tags: [
          ['p', ana.publicKey, '', 'ana']
        ],
        createdAt: ahora + 3);
    expect((await publicar(cBeto, sigue))[2], isTrue);
    var r = await pedir(cBeto, 'q-kind3', {
      'authors': [beto.publicKey],
      'kinds': [3]
    });
    expect(r.eventos.map((e) => e['id']), [sigue.id]);
    expect((r.eventos.single['tags'] as List).first[1], ana.publicKey);

    // En vivo por la suscripción abierta.
    final nota3 = Event.create(ana,
        kind: 1, content: 'nota en vivo', createdAt: ahora + 4);
    expect((await publicar(cAna, nota3))[2], isTrue);
    final vivo = await cBeto.siguiente();
    print('en vivo para Beto: ${vivo[0]} ${vivo[1]} ${vivo[2]['content']}');
    expect(vivo[0], 'EVENT');
    expect(vivo[1], 'sigue-a');
    expect(vivo[2]['id'], nota3.id);

    // Deja de seguir: kind 3 nuevo sin Ana + CLOSE.
    final deja = Event.create(beto, kind: 3, content: '', createdAt: ahora + 5);
    expect((await publicar(cBeto, deja))[2], isTrue);
    cBeto.enviar(['CLOSE', 'sigue-a']);

    final nota4 = Event.create(ana,
        kind: 1, content: 'ya no me seguís', createdAt: ahora + 6);
    expect((await publicar(cAna, nota4))[2], isTrue);

    // La nota quedó guardada, pero nada llegó en vivo por la sub
    // cerrada: si siguiera viva, el EVENT 'sigue-a' estaría encolado
    // antes que la respuesta de este REQ nuevo.
    cBeto.enviar([
      'REQ',
      'q-notas',
      {
        'authors': [ana.publicKey],
        'kinds': [1]
      }
    ]);
    final notas = <Map<String, dynamic>>[];
    while (true) {
      final m = await cBeto.siguiente();
      expect(m[1], isNot('sigue-a'),
          reason: 'llegó en vivo tras dejar de seguir: $m');
      if (m[0] == 'EOSE') break;
      notas.add((m[2] as Map).cast<String, dynamic>());
    }
    cBeto.enviar(['CLOSE', 'q-notas']);
    print('Beto no recibió nada en vivo tras el CLOSE; '
        'historial: ${notas.map((e) => e['content']).toList()}');
    expect(notas.map((e) => e['id']), contains(nota4.id));
    r = await pedir(cBeto, 'q-kind3-final', {
      'authors': [beto.publicKey],
      'kinds': [3]
    });
    expect(r.eventos, hasLength(1));
    expect(r.eventos.single['id'], deja.id);
    expect(r.eventos.single['tags'], isEmpty);
    print('kind 3 final de Beto: tags=${r.eventos.single['tags']} (sin Ana)');
  });

  test('NIP-02: forma inválida se rechaza y no se guarda', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final beto = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.conectar();

    // Válida completa: relay hint + petname + content histórico
    // JSON de relays read/write.
    final valida = Event.create(beto,
        kind: 3,
        content: jsonEncode({
          'wss://relay.example.com': {'read': true, 'write': false}
        }),
        tags: [
          ['p', ana.publicKey, 'wss://relay.example.com', 'ana'],
          ['p', carla.publicKey],
        ],
        createdAt: ahora);
    expect((await publicar(c, valida))[2], isTrue);
    var r = await pedir(c, 'q-p', {
      'kinds': [3],
      '#p': [carla.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [valida.id]);

    final invalidas = <Event>[
      // p que no es pubkey hex64.
      Event.create(beto,
          kind: 3,
          content: '',
          tags: [
            ['p', 'ana']
          ],
          createdAt: ahora + 1),
      // Pubkey repetida.
      Event.create(beto,
          kind: 3,
          content: '',
          tags: [
            ['p', ana.publicKey],
            ['p', ana.publicKey, '', 'otra vez'],
          ],
          createdAt: ahora + 2),
      // Relay hint que no es ws/wss.
      Event.create(beto,
          kind: 3,
          content: '',
          tags: [
            ['p', ana.publicKey, 'https://relay.example.com']
          ],
          createdAt: ahora + 3),
      // Content que no es vacío ni JSON de relays.
      Event.create(beto, kind: 3, content: 'sigo a ana', createdAt: ahora + 4),
      Event.create(beto,
          kind: 3,
          content: jsonEncode({
            'wss://relay.example.com': {'read': 'sí'}
          }),
          createdAt: ahora + 5),
    ];
    for (final e in invalidas) {
      final ok = await publicar(c, e);
      print('kind 3 inválida -> $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-02'));
    }
    // Ninguna inválida pisó la válida (reemplazable: sigue esa).
    r = await pedir(c, 'q-final', {
      'authors': [beto.publicKey],
      'kinds': [3]
    });
    expect(r.eventos.map((e) => e['id']), [valida.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(2));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
