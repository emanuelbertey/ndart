/// The outer signature goes through the id+sig cache of
/// event.dart: repeating the same event with invalid signature
/// —or the same valid ephemeral, which is not stored— does not pay
/// Schnorr in the pool again (external bench).
/// Before only embedded signatures seeded the cache.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

String _garbage(String seed) =>
    sha256.convert(utf8.encode(seed)).toString() * 2;

Future<WsClient> _start() async {
  final dir = await Directory.systemTemp.createTemp('repeated_signature');
  final store = SqliteStore.open('${dir.path}/relay.db');
  final relay = RelayNostr(
    store,
    wsWorkers: 1,
    verificationWorkers: 2,
    verificationQueueCap: 64,
  );
  await relay.listen(port: 0);
  addTearDown(() async {
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
  return WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
}

void main() {
  test(
    'same invalid signature: cache is seeded and rejected the same',
    () async {
      final c = await _start();
      final author = NostrKeys.generate();
      final note = Event.create(
        author,
        kind: 1,
        content: 'firma repetida mala',
      );
      final bad = Event(
        id: note.id,
        pubkey: note.pubkey,
        createdAt: note.createdAt,
        kind: note.kind,
        tags: note.tags,
        content: note.content,
        sig: _garbage('repetida-mala'),
      );
      expect(Event.signatureInCache(bad.id, bad.sig), isNull);
      for (var i = 0; i < 3; i++) {
        c.send(['EVENT', bad.toJson()]);
        final ok = await c.next();
        expect(ok[0], 'OK');
        expect(ok[1], bad.id);
        expect(ok[2], isFalse, reason: '$ok');
        expect(ok[3], contains('firma Schnorr no verifica'));
      }
      // The pool result stayed in the cache: the repeat
      // no longer takes a verification queue slot.
      expect(Event.signatureInCache(bad.id, bad.sig), isFalse);
    },
  );

  test('same valid ephemeral repeated: always OK and cache seeded', () async {
    final c = await _start();
    final author = NostrKeys.generate();
    final ephemeral = Event.create(
      author,
      kind: 20001,
      content: 'efimero repetido',
    );
    expect(Event.signatureInCache(ephemeral.id, ephemeral.sig), isNull);
    for (var i = 0; i < 3; i++) {
      c.send(['EVENT', ephemeral.toJson()]);
      final ok = await c.next();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
    }
    expect(Event.signatureInCache(ephemeral.id, ephemeral.sig), isTrue);
  });
}
