// NIP-09 test over WebSocket: kind 5 deletion by `e` tag and by
// `a` coordinate, refusal to delete others' and to re-publish
// deleted stuff, and a new version of an addressable after deletion.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('NIP-09: delete by e and by a, author only, no resurrection', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip09_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final author = NostrKeys.generate();
    final other = NostrKeys.generate();
    final t0 = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var sub = 0;

    Future<List<dynamic>> publish(Event e) async {
      client.send(['EVENT', e.toJson()]);
      final ok = await client.next();
      print('OK ${e.kind} -> $ok');
      expect(ok[0], 'OK');
      expect(ok[1], e.id);
      return ok;
    }

    Future<List<String>> requestIds(Map<String, dynamic> filter) async {
      final id = 'sub${sub++}';
      client.send(['REQ', id, filter]);
      final ids = <String>[];
      while (true) {
        final m = await client.next();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT');
        ids.add((m[2] as Map)['id'] as String);
      }
      client.send(['CLOSE', id]);
      return ids;
    }

    // Author kind 1 note.
    final note = Event.create(
      author,
      kind: 1,
      content: 'borrame',
      createdAt: t0,
    );
    expect((await publish(note))[2], isTrue);
    expect(
      await requestIds({
        'kinds': [1],
      }),
      [note.id],
    );

    // Another author cannot delete it: OK false and the note stays.
    final deletedForeign = Event.create(
      other,
      kind: 5,
      content: 'no es mía',
      tags: [
        ['e', note.id],
        ['k', '1'],
      ],
      createdAt: t0 + 1,
    );
    final okForeign = await publish(deletedForeign);
    expect(okForeign[2], isFalse);
    expect(okForeign[3], contains('otro autor'));
    expect(
      await requestIds({
        'kinds': [1],
      }),
      [note.id],
    );

    // The author deletes it: disappears from REQ, kind 5 stays stored.
    final deleted = Event.create(
      author,
      kind: 5,
      content: 'me arrepentí',
      tags: [
        ['e', note.id],
        ['k', '1'],
      ],
      createdAt: t0 + 2,
    );
    expect((await publish(deleted))[2], isTrue);
    expect(
      await requestIds({
        'kinds': [1],
      }),
      isEmpty,
    );
    expect(
      await requestIds({
        'kinds': [5],
      }),
      [deleted.id],
    );

    // Re-publishing deleted stuff: blocked.
    final okResurrected = await publish(note);
    expect(okResurrected[2], isFalse);
    expect(okResurrected[3], startsWith('blocked:'));

    // Addressable kind 30023 deleted by `a` coordinate.
    final articleV1 = Event.create(
      author,
      kind: 30023,
      content: 'versión 1',
      tags: [
        ['d', 'articulo'],
      ],
      createdAt: t0 + 3,
    );
    expect((await publish(articleV1))[2], isTrue);
    final deletionByCoordinate = Event.create(
      author,
      kind: 5,
      content: '',
      tags: [
        ['a', '30023:${author.publicKey}:articulo'],
      ],
      createdAt: t0 + 4,
    );
    expect((await publish(deletionByCoordinate))[2], isTrue);
    expect(
      await requestIds({
        'kinds': [30023],
      }),
      isEmpty,
    );
    // v1 (before the deletion) does not resurrect...
    expect((await publish(articleV1))[2], isFalse);
    // ...but a v2 after the deletion does get in.
    final articleV2 = Event.create(
      author,
      kind: 30023,
      content: 'versión 2',
      tags: [
        ['d', 'articulo'],
      ],
      createdAt: t0 + 5,
    );
    expect((await publish(articleV2))[2], isTrue);
    expect(
      await requestIds({
        'kinds': [30023],
      }),
      [articleV2.id],
    );

    // Early deletion: kind 5 arrives before the note.
    final noteFuture = Event.create(
      author,
      kind: 1,
      content: 'nunca',
      createdAt: t0 + 6,
    );
    final deletedPrevious = Event.create(
      author,
      kind: 5,
      content: '',
      tags: [
        ['e', noteFuture.id],
      ],
      createdAt: t0 + 7,
    );
    expect((await publish(deletedPrevious))[2], isTrue);
    final okFuture = await publish(noteFuture);
    expect(okFuture[2], isFalse);
    expect(okFuture[3], startsWith('blocked:'));
    expect(
      await requestIds({
        'kinds': [1],
      }),
      isEmpty,
    );

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
