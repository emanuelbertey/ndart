/// NIP-43: invite 28935, join 28934 con claim, alta 8000 y lista
/// 13534 firmadas por self con tag -, leave 28936 y baja 8001.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-43 join/leave con claim', () async {
    final t = await levantar();
    final yo = NostrKeys.generate();
    final cli = await t.conectar();
    await autenticar(cli, yo);

    // Claim inválido: restricted.
    var join = Event.create(yo, kind: 28934, content: '', tags: [
      ['-'],
      ['claim', 'no-existe'],
    ]);
    var ok = await publicar(cli, join);
    expect(ok[2], isFalse);
    expect(ok[3] as String, startsWith('restricted:'));

    // Pedir invitación 28935: claim firmado por el relay.
    final inv = await pedir(cli, 'inv', {
      'kinds': [28935]
    });
    expect(inv.eventos, hasLength(1));
    final eventoInv = inv.eventos.single;
    expect(eventoInv['pubkey'], t.identity.publicKey);
    final tags = (eventoInv['tags'] as List).cast<List>();
    expect(tags.any((x) => x[0] == '-'), isTrue);
    final claim = tags.firstWhere((x) => x[0] == 'claim')[1] as String;

    join = Event.create(yo, kind: 28934, content: '', tags: [
      ['-'],
      ['claim', claim],
    ]);
    ok = await publicar(cli, join);
    expect(ok[2], isTrue, reason: '$ok');

    // Alta 8000 y lista 13534 de self, con member yo.
    var r = await pedir(cli, 'alta', {
      'kinds': [8000]
    });
    expect(r.eventos.single['pubkey'], t.identity.publicKey);
    r = await pedir(cli, 'lista', {
      'kinds': [13534]
    });
    final miembros = (r.eventos.single['tags'] as List).cast<List>();
    expect(
        miembros.any((x) => x[0] == 'member' && x[1] == yo.publicKey), isTrue);

    // Join de nuevo: duplicate OK.
    ok = await publicar(
        cli,
        Event.create(yo, kind: 28934, content: '', tags: [
          ['-'],
          ['claim', claim],
        ]));
    expect(ok[2], isTrue);
    expect(ok[3] as String, startsWith('duplicate:'));

    // Leave: baja 8001 y lista sin yo.
    ok = await publicar(
        cli,
        Event.create(yo, kind: 28936, content: '', tags: [
          ['-']
        ]));
    expect(ok[2], isTrue);
    r = await pedir(cli, 'baja', {
      'kinds': [8001]
    });
    expect(r.eventos, hasLength(1));
    r = await pedir(cli, 'lista2', {
      'kinds': [13534]
    });
    final miembros2 = (r.eventos.single['tags'] as List).cast<List>();
    expect(miembros2.any((x) => x[0] == 'member' && x[1] == yo.publicKey),
        isFalse);
    expect((await t.info11())['supported_nips'], contains(43));
    expect((await t.info11())['self'], t.identity.publicKey);
    await t.close();
  });
}
