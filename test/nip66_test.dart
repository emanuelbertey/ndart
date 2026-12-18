/// Test NIP-66 por WebSocket: descubrimiento 30166 de la
/// spec en vivo (d URL, n clearnet, N, R con !, g, l, t,
/// rtt-open) que reemplaza por autor+d, otro monitor sobre
/// el mismo relay convive, anuncio 10166 (frequency, timeout
/// por chequeo, c, g) que reemplaza por autor, se sirve por
/// #d. Rechazos sin guardar: 30166 sin d/con dos d/d no
/// URL, rtt no numérico, n desconocida, N no numérico, R
/// desconocido, k fuera de rango, g roto, content no JSON;
/// 10166 sin frequency, frequency 0, timeout roto, c en
/// mayúscula/repetido. NIP-11 declara 65 y 66.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-66: 30166/10166 en vivo, reemplazo y rechazos', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final monitor = NostrKeys.generate();
    final otro = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.conectar();
    final lector = await rt.conectar();
    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [30166, 10166]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Event descubrimiento(NostrKeys quien, List<List<String>> tags,
            {int ts = 0, String content = ''}) =>
        Event.create(quien,
            kind: 30166, content: content, tags: tags, createdAt: ahora + ts);
    List<List<String>> tagsSpec(String rtt) => [
          ['d', 'wss://some.ejemplo.com/'],
          ['n', 'clearnet'],
          ['N', '40'],
          ['N', '33'],
          ['R', '!payment'],
          ['R', 'auth'],
          ['g', 'ww8p1r4t8'],
          ['l', 'en', 'ISO-639-1'],
          ['t', 'nsfw'],
          ['rtt-open', rtt],
          ['rtt-read', '120'],
          ['k', '1'],
          ['k', '!4'],
          ['T', 'PrivateInbox'],
        ];

    final valido = descubrimiento(monitor, tagsSpec('234'),
        content: jsonEncode({
          'name': 'some',
          'supported_nips': [1, 40]
        }));
    expect((await publicar(c, valido))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], valido.id);

    final v2 = descubrimiento(monitor, tagsSpec('90'), ts: 10);
    expect((await publicar(c, v2))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], v2.id);
    final deOtro = descubrimiento(otro, tagsSpec('300'), ts: 11);
    expect((await publicar(c, deOtro))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], deOtro.id);

    Event anuncio(List<List<String>> tags, {int ts = 0}) =>
        Event.create(monitor,
            kind: 10166, content: '', tags: tags, createdAt: ahora + ts);
    final anuncioValido = anuncio([
      ['timeout', 'open', '5000'],
      ['timeout', 'read', '3000'],
      ['frequency', '3600'],
      ['c', 'ws'],
      ['c', 'nip11'],
      ['g', 'ww8p1r4t8'],
    ], ts: 12);
    expect((await publicar(c, anuncioValido))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], anuncioValido.id);
    lector.enviar(['CLOSE', 'vivo']);

    final porD = await pedir(c, 'qd', {
      'kinds': [30166],
      '#d': ['wss://some.ejemplo.com/'],
    });
    expect(porD.eventos.map((e) => e['id']).toSet(), {v2.id, deOtro.id});

    final rechazos = <Event>[
      descubrimiento(
          monitor,
          [
            ['n', 'clearnet']
          ],
          ts: 20),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['d', 'wss://b.ejemplo.com'],
          ],
          ts: 21),
      descubrimiento(
          monitor,
          [
            ['d', 'https://ejemplo.com']
          ],
          ts: 22),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['rtt-open', 'rapido'],
          ],
          ts: 23),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['n', 'marte'],
          ],
          ts: 24),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['N', 'sesenta'],
          ],
          ts: 25),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['R', '!gratis'],
          ],
          ts: 26),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['k', '99999'],
          ],
          ts: 27),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['g', 'con espacios'],
          ],
          ts: 28),
      descubrimiento(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com']
          ],
          ts: 29,
          content: 'no json'),
      anuncio([
        ['c', 'open']
      ], ts: 30),
      anuncio([
        ['frequency', '0']
      ], ts: 31),
      anuncio([
        ['frequency', '60'],
        ['timeout', 'open', 'lento'],
      ], ts: 32),
      anuncio([
        ['frequency', '60'],
        ['c', 'OPEN'],
      ], ts: 33),
      anuncio([
        ['frequency', '60'],
        ['c', 'open'],
        ['c', 'open'],
      ], ts: 34),
    ];
    for (final malo in rechazos) {
      final ok = await publicar(c, malo);
      expect(ok[2], isFalse, reason: '${malo.kind} ${malo.tags}');
      expect(ok[3], contains('NIP-66'));
    }
    final sigue = await pedir(c, 'q2', {
      'kinds': [30166],
      'authors': [monitor.publicKey],
    });
    expect(sigue.eventos.single['id'], v2.id);

    final info = await rt.info11();
    expect(info['supported_nips'], containsAll([65, 66]));
  });
}
