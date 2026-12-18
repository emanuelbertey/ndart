/// Test NIP-65 por WebSocket: lista 10002 de la spec en vivo
/// (r sin marcador = read+write, write y read), edición que
/// reemplaza por autor, otro autor convive, se sirve por
/// autor y #r. Rechazos sin guardar ni pisar la válida: sin
/// r, r no ws(s), marcador desconocido, relay repetido
/// (también disfrazado con barra final), content no vacío.
/// NIP-11 declara 65 y 66.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-65: lista 10002 en vivo, reemplazo y rechazos', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final alice = NostrKeys.generate();
    final otro = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.conectar();
    final lector = await rt.conectar();
    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [10002]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Event lista(NostrKeys quien, List<List<String>> tags,
            {int ts = 0, String content = ''}) =>
        Event.create(quien,
            kind: 10002, content: content, tags: tags, createdAt: ahora + ts);

    final valida = lista(alice, [
      ['r', 'wss://alicerelay.ejemplo.com'],
      ['r', 'wss://expensive.ejemplo.com', 'write'],
      ['r', 'wss://nostr.ejemplo.com', 'read'],
    ]);
    expect((await publicar(c, valida))[2], isTrue);
    final enVivo = await lector.siguiente();
    expect(enVivo[0], 'EVENT');
    expect(enVivo[2]['id'], valida.id);

    // Edición reemplaza; la vieja no pisa.
    final v2 = lista(
        alice,
        [
          ['r', 'wss://nuevo.ejemplo.com'],
        ],
        ts: 10);
    expect((await publicar(c, v2))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], v2.id);
    expect(
        (await publicar(
            c,
            lista(
                alice,
                [
                  ['r', 'wss://viejo.ejemplo.com']
                ],
                ts: 5)))[2],
        isTrue);
    final deOtro = lista(
        otro,
        [
          ['r', 'wss://nuevo.ejemplo.com', 'read'],
        ],
        ts: 11);
    expect((await publicar(c, deOtro))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], deOtro.id);
    lector.enviar(['CLOSE', 'vivo']);

    final pedido = await pedir(c, 'q', {
      'kinds': [10002],
      'authors': [alice.publicKey],
    });
    expect(pedido.eventos.single['id'], v2.id);
    final porR = await pedir(c, 'qr', {
      '#r': ['wss://nuevo.ejemplo.com']
    });
    expect(porR.eventos.map((e) => e['id']).toSet(), {v2.id, deOtro.id});

    final rechazos = <Event>[
      lista(alice, [], ts: 20),
      lista(
          alice,
          [
            ['r', 'https://ejemplo.com']
          ],
          ts: 21),
      lista(
          alice,
          [
            ['r', 'wss://ejemplo.com', 'ambos']
          ],
          ts: 22),
      lista(
          alice,
          [
            ['r', 'wss://ejemplo.com'],
            ['r', 'wss://ejemplo.com/', 'read'],
          ],
          ts: 23),
      lista(
          alice,
          [
            ['r', 'wss://ejemplo.com']
          ],
          ts: 24,
          content: 'hola'),
      lista(
          alice,
          [
            ['r']
          ],
          ts: 25),
    ];
    for (final malo in rechazos) {
      final ok = await publicar(c, malo);
      expect(ok[2], isFalse, reason: '${malo.tags} ${malo.content}');
      expect(ok[3], contains('NIP-65'));
    }
    final sigue = await pedir(c, 'q2', {
      'kinds': [10002],
      'authors': [alice.publicKey],
    });
    expect(sigue.eventos.single['id'], v2.id);

    final info = await rt.info11();
    expect(info['supported_nips'], containsAll([65, 66]));
  });
}
