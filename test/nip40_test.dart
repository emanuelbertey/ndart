// NIP-40 test over WebSocket: expired does not get in, malformed tag
// does not get in, what expires stops being served and is purged from SQLite,
// what has no expiration stays, and NIP-11 declares 40.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/expiration.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('NIP-40: expiration by expiration tag', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip40_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final author = NostrKeys.generate();
    int now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var sub = 0;

    Future<List<dynamic>> publish(Event e) async {
      client.send(['EVENT', e.toJson()]);
      final ok = await client.next();
      print('OK kind=${e.kind} tags=${e.tags} -> $ok');
      expect(ok[0], 'OK');
      expect(ok[1], e.id);
      return ok;
    }

    Future<List<String>> requestIds() async {
      final id = 'sub${sub++}';
      client.send([
        'REQ',
        id,
        {
          'kinds': [1],
        },
      ]);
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

    // Parsing: without tag does not expire; at the exact second still lives.
    final withoutTag = Event.create(author, kind: 1, content: 'eterna');
    expect(Expiration.fromEvent(withoutTag).timestamp, isNull);
    final expires = now() + 2;
    final ephemeralKey = Event.create(
      author,
      kind: 1,
      content: 'vence pronto',
      tags: [
        ['expiration', '$expires'],
      ],
    );
    expect(Expiration.fromEvent(ephemeralKey).expiredAt(expires), isFalse);
    expect(Expiration.fromEvent(ephemeralKey).expiredAt(expires + 1), isTrue);

    // Already expired when publishing: rejected and not served.
    final dead = Event.create(
      author,
      kind: 1,
      content: 'ya venció',
      tags: [
        ['expiration', '${now() - 10}'],
      ],
    );
    final okDead = await publish(dead);
    expect(okDead[2], isFalse);
    expect(okDead[3], contains('expirado'));

    // Malformed tag: rejected.
    final broken = Event.create(
      author,
      kind: 1,
      content: 'tag roto',
      tags: [
        ['expiration', 'mañana'],
      ],
    );
    final okBroken = await publish(broken);
    expect(okBroken[2], isFalse);
    expect(okBroken[3], contains('mal formado'));

    // Alive with future expiration + eternal: both are served.
    expect((await publish(ephemeralKey))[2], isTrue);
    expect((await publish(withoutTag))[2], isTrue);
    expect(await requestIds(), containsAll([ephemeralKey.id, withoutTag.id]));
    expect(store.totalCount, 2);

    // Past the expiry: REQ no longer serves it and SQLite purged it.
    final waitMs =
        (expires + 1) * 1000 - DateTime.now().millisecondsSinceEpoch + 300;
    if (waitMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
    expect(await requestIds(), [withoutTag.id]);
    expect(store.totalCount, 1, reason: 'expired purged from SQLite');

    // Re-publishing the expired one does not get in either.
    expect((await publish(ephemeralKey))[2], isFalse);

    // NIP-11 declares 40 (and 11, which was already served undeclared).
    final http = HttpClient();
    final request = await http.getUrl(
      Uri.parse('http://127.0.0.1:${relay.port}/'),
    );
    request.headers.set('Accept', 'application/nostr+json');
    final response = await request.close();
    final info = jsonDecode(await utf8.decodeStream(response)) as Map;
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], containsAll([1, 9, 11, 40]));
    expect(response.headers.value('access-control-allow-origin'), '*');
    http.close();

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
