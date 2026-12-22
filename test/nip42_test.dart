// NIP-42 test over WebSocket: asking 1059 without auth triggers
// AUTH challenge + CLOSED auth-required; answering kind 22242
// signed with challenge+relay authenticates; fake challenge and
// expired AUTH are rejected. NIP-11 declares 42.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

Event auth(NostrKeys keys, String challenge, {int? createdAt}) => Event.create(
  keys,
  kind: 22242,
  content: '',
  createdAt: createdAt,
  tags: [
    ['relay', 'ws://127.0.0.1'],
    ['challenge', challenge],
  ],
);

void main() {
  test('NIP-42: authentication with challenge', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip42_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final ana = NostrKeys.generate();

    // Without auth: challenge + CLOSED auth-required.
    client.send([
      'REQ',
      'dm',
      {
        'kinds': [1059],
      },
    ]);
    final challengeMsg = await client.next();
    print('challenge -> $challengeMsg');
    expect(challengeMsg[0], 'AUTH');
    final challenge = challengeMsg[1] as String;
    expect(challenge.length, 64);
    final closed = await client.next();
    expect(closed[0], 'CLOSED');
    expect(closed[2], startsWith('auth-required:'));

    // Fake challenge: OK false.
    client.send(['AUTH', auth(ana, '00' * 32).toJson()]);
    var ok = await client.next();
    print('fake auth -> $ok');
    expect(ok[0], 'OK');
    expect(ok[2], isFalse);

    // Expired: OK false.
    final expired = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3600;
    client.send(['AUTH', auth(ana, challenge, createdAt: expired).toJson()]);
    ok = await client.next();
    expect(ok[2], isFalse, reason: '$ok');

    // Correct: OK true and can now ask 1059 (empty, EOSE).
    client.send(['AUTH', auth(ana, challenge).toJson()]);
    ok = await client.next();
    print('good auth -> $ok');
    expect(ok[2], isTrue, reason: '$ok');
    client.send([
      'REQ',
      'dm',
      {
        'kinds': [1059],
      },
    ]);
    expect((await client.next())[0], 'EOSE');

    final http = HttpClient();
    final response = await (await http.get(
      '127.0.0.1',
      relay.port,
      '/',
    )).close();
    final info = jsonDecode(await response.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(42));

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
