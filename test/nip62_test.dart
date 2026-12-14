/// NIP-62 vanish: borra autor + 1059 dirigido, anti-rebroadcast,
/// vanish ajeno no aplica, URL propia sí, sin tag relay inválido.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-62 ALL_RELAYS', () async {
    final t = await levantar(urlPublica: 'ws://127.0.0.1:7777');
    final yo = ClavesNostr.generar();
    final otro = ClavesNostr.generar();
    final cli = await t.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final nota = Evento.crear(yo, kind: 1, content: 'borrame');
    expect((await publicar(cli, nota))[2], isTrue);
    final notaOtro = Evento.crear(otro, kind: 1, content: 'quedate');
    expect((await publicar(cli, notaOtro))[2], isTrue);
    final wrap = Evento.crear(otro,
        kind: 1059,
        content:
            'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        tags: [
          ['p', yo.publica]
        ]);
    expect((await publicar(cli, wrap))[2], isTrue);

    // Vanish para otro relay: no borra acá.
    final ajeno =
        Evento.crear(yo, kind: 62, content: '', createdAt: ahora, tags: [
      ['relay', 'wss://otro.example']
    ]);
    expect((await publicar(cli, ajeno))[2], isTrue);
    var r = await pedir(cli, 'a', {
      'authors': [yo.publica],
      'kinds': [1]
    });
    expect(r.eventos, hasLength(1));

    final vanish =
        Evento.crear(yo, kind: 62, content: '', createdAt: ahora + 10, tags: [
      ['relay', 'ALL_RELAYS']
    ]);
    expect((await publicar(cli, vanish))[2], isTrue);
    r = await pedir(cli, 'b', {
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']), [notaOtro.id]);
    r = await pedir(cli, 'c', {
      'kinds': [1059]
    });
    expect(r.eventos, isEmpty);

    final re = await publicar(cli, nota);
    expect(re[2], isFalse);
    expect(re[3] as String, startsWith('blocked:'));

    final nuevo =
        Evento.crear(yo, kind: 1, content: 'volví', createdAt: ahora + 100);
    expect((await publicar(cli, nuevo))[2], isTrue);

    final sinTag = Evento.crear(otro, kind: 62, content: '');
    expect((await publicar(cli, sinTag))[2], isFalse);
    expect((await t.info11())['supported_nips'], contains(62));
    await t.cerrar();
  });

  test('NIP-62 por URL propia', () async {
    final t = await levantar(urlPublica: 'ws://127.0.0.1:7777');
    final yo = ClavesNostr.generar();
    final cli = await t.conectar();
    expect((await publicar(cli, Evento.crear(yo, kind: 1, content: 'x')))[2],
        isTrue);
    final v = Evento.crear(yo, kind: 62, content: '', tags: [
      ['relay', 'ws://127.0.0.1:7777']
    ]);
    expect((await publicar(cli, v))[2], isTrue);
    final r = await pedir(cli, 'a', {
      'kinds': [1]
    });
    expect(r.eventos, isEmpty);
    await t.cerrar();
  });
}
