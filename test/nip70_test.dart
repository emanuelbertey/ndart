// NIP-70 test over WebSocket: protected event (["-"] tag) without
// auth receives AUTH challenge + OK auth-required and is not stored;
// authenticated as another does not get in either; the authenticated author
// (NIP-42) does publish it and it stays in SQLite; a kind 6 repost
// embedding the protected one is rejected. NIP-11 declares 70.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

Event auth(NostrKeys keys, String challenge) => Event.create(
  keys,
  kind: 22242,
  content: '',
  tags: [
    ['relay', 'ws://127.0.0.1'],
    ['challenge', challenge],
  ],
);

/// Publishes expecting NIP-70 rejection: first AUTH, then OK.
/// Returns the issued challenge.
Future<String> publishProtectedRejected(WsClient client, Event event) async {
  client.send(['EVENT', event.toJson()]);
  final challengeMsg = await client.next();
  print('protected without authenticated author -> $challengeMsg');
  expect(challengeMsg[0], 'AUTH');
  final ok = await client.next();
  print('  -> $ok');
  expect(ok[0], 'OK');
  expect(ok[1], event.id);
  expect(ok[2], isFalse);
  expect(ok[3], startsWith('auth-required:'));
  return challengeMsg[1] as String;
}

Future<void> authenticate(
  WsClient client,
  NostrKeys keys,
  String challenge,
) async {
  client.send(['AUTH', auth(keys, challenge).toJson()]);
  final ok = await client.next();
  print('AUTH -> $ok');
  expect(ok[0], 'OK');
  expect(ok[2], isTrue, reason: '$ok');
}

void main() {
  test(
    'NIP-70: protected only published by its authenticated author',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_nip70_test');
      final store = SqliteStore.open('${dir.path}/relay.db');
      final relay = RelayNostr(store);
      await relay.listen(port: 0);
      final url = 'ws://127.0.0.1:${relay.port}';
      final ana = NostrKeys.generate();
      final beto = NostrKeys.generate();
      final protected = Event.create(
        ana,
        kind: 1,
        content: 'solo para este relay',
        tags: [
          ['-'],
        ],
      );

      // Anonymous: AUTH + auth-required, and not stored.
      final wsAnon = await WebSocket.connect(url);
      final anon = WsClient(wsAnon);
      await publishProtectedRejected(anon, protected);
      expect(store.totalCount, 0);

      // Bypass with ["-", "x"]: also protected, also rejected.
      final withExtra = Event.create(
        ana,
        kind: 1,
        content: 'bypass',
        tags: [
          ['-', 'x'],
        ],
      );
      await publishProtectedRejected(anon, withExtra);
      expect(store.totalCount, 0);

      // Beto authenticated as Beto: still cannot publish Ana stuff.
      final wsBeto = await WebSocket.connect(url);
      final clientBeto = WsClient(wsBeto);
      final challengeBeto = await publishProtectedRejected(
        clientBeto,
        protected,
      );
      await authenticate(clientBeto, beto, challengeBeto);
      await publishProtectedRejected(clientBeto, protected);
      expect(store.totalCount, 0);

      // Ana: first attempt triggers AUTH, authenticates and re-publishes.
      final wsAna = await WebSocket.connect(url);
      final clientAna = WsClient(wsAna);
      final challengeAna = await publishProtectedRejected(clientAna, protected);
      await authenticate(clientAna, ana, challengeAna);
      clientAna.send(['EVENT', protected.toJson()]);
      var ok = await clientAna.next();
      print('protected by its authenticated author -> $ok');
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
      expect(store.totalCount, 1);
      expect(
        store
            .query([
              Filter({
                'ids': [protected.id],
              }),
            ])
            .map((e) => e.id),
        [protected.id],
      );

      // Kind 6 repost embedding the protected one: rejected, not stored.
      final repost = Event.create(
        beto,
        kind: 6,
        content: jsonEncode(protected.toJson()),
        tags: [
          ['e', protected.id],
        ],
      );
      clientBeto.send(['EVENT', repost.toJson()]);
      ok = await clientBeto.next();
      print('repost with embedded protected -> $ok');
      expect(ok[0], 'OK');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-70'));
      expect(store.totalCount, 1);

      // Control: regular note without auth and its embedded repost do get in.
      final common = Event.create(ana, kind: 1, content: 'nota común');
      anon.send(['EVENT', common.toJson()]);
      ok = await anon.next();
      expect(ok[2], isTrue, reason: '$ok');
      final repostCommon = Event.create(
        beto,
        kind: 6,
        content: jsonEncode(common.toJson()),
        tags: [
          ['e', common.id],
        ],
      );
      clientBeto.send(['EVENT', repostCommon.toJson()]);
      ok = await clientBeto.next();
      print('regular repost -> $ok');
      expect(ok[2], isTrue, reason: '$ok');
      expect(store.totalCount, 3);

      final http = HttpClient();
      final response = await (await http.get(
        '127.0.0.1',
        relay.port,
        '/',
      )).close();
      final info = jsonDecode(await response.transform(utf8.decoder).join());
      print('NIP-11 supported_nips: ${info['supported_nips']}');
      expect(info['supported_nips'], contains(70));

      await wsAnon.close();
      await wsBeto.close();
      await wsAna.close();
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );
}
