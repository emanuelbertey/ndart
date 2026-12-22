/// Secondary signatures to the isolate pool: NIP-26 delegation
/// token and embedded event (NIP-18 repost) are no longer
/// verified synchronously on the main thread when
/// the garbage varies per EVENT (external bench).
/// With the pool queue at 0 and one worker, the outer
/// signature takes the only slot and the secondary does not fit:
/// the rejection is `rate-limited`, not the validator
/// reason — that proves the secondary goes to the pool.
/// With a normal pool the semantics are as always.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/delegation.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

String _garbage(String seed) =>
    sha256.convert(utf8.encode(seed)).toString() * 2;

Future<WsClient> _start({required int workers, required int queue}) async {
  final dir = await Directory.systemTemp.createTemp('secondary_signature');
  final store = SqliteStore.open('${dir.path}/relay.db');
  final relay = RelayNostr(
    store,
    wsWorkers: 1,
    verificationWorkers: workers,
    verificationQueueCap: queue,
  );
  await relay.listen(port: 0);
  addTearDown(() async {
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
  return WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
}

Event _delegatedGarbage(String seed) {
  final delegate = NostrKeys.generate();
  final delegator = NostrKeys.generate();
  return Event.create(
    delegate,
    kind: 1,
    content: 'delegada $seed',
    tags: [
      ['delegation', delegator.publicKey, 'kind=1', _garbage(seed)],
    ],
  );
}

Event _repostGarbage(String seed) {
  final author = NostrKeys.generate();
  final internal = NostrKeys.generate();
  final note = Event.create(internal, kind: 1, content: 'interna $seed');
  final embedded = Event(
    id: note.id,
    pubkey: note.pubkey,
    createdAt: note.createdAt,
    kind: note.kind,
    tags: note.tags,
    content: note.content,
    sig: _garbage('embebido-$seed'),
  );
  return Event.create(
    author,
    kind: 6,
    content: jsonEncode(embedded.toJson()),
    tags: [
      ['e', note.id],
      ['p', internal.publicKey],
    ],
  );
}

void main() {
  test('secondary without pool slot: rate-limited, not synchronous', () async {
    final c = await _start(workers: 1, queue: 0);
    for (final event in [
      _delegatedGarbage('cola-token'),
      _repostGarbage('cola-repost'),
    ]) {
      c.send(['EVENT', event.toJson()]);
      final ok = await c.next();
      expect(ok[0], 'OK');
      expect(ok[2], isFalse);
      expect(ok[3], startsWith('rate-limited: cola de verificación'));
    }
  });

  test('with normal pool the semantics do not change', () async {
    final c = await _start(workers: 2, queue: 64);
    final delegate = NostrKeys.generate();
    final delegator = NostrKeys.generate();
    final good = Event.create(
      delegate,
      kind: 1,
      content: 'delegada buena',
      tags: [delegationTag(delegator, delegate.publicKey, 'kind=1')],
    );
    c.send(['EVENT', good.toJson()]);
    var ok = await c.next();
    expect(ok[2], isTrue, reason: '$ok');

    final badOne = _delegatedGarbage('token-malo');
    c.send(['EVENT', badOne.toJson()]);
    ok = await c.next();
    expect(ok[2], isFalse);
    expect(ok[3], contains('token de delegación no verifica'));

    final author = NostrKeys.generate();
    final internal = NostrKeys.generate();
    final note = Event.create(internal, kind: 1, content: 'para repostear');
    final repost = Event.create(
      author,
      kind: 6,
      content: jsonEncode(note.toJson()),
      tags: [
        ['e', note.id],
        ['p', internal.publicKey],
      ],
    );
    c.send(['EVENT', repost.toJson()]);
    ok = await c.next();
    expect(ok[2], isTrue, reason: '$ok');

    final repostBad = _repostGarbage('repost-malo');
    c.send(['EVENT', repostBad.toJson()]);
    ok = await c.next();
    expect(ok[2], isFalse);
    expect(ok[3], contains('embebido en el repost no verifica'));
  });
}
