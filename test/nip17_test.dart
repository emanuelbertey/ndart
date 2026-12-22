// NIP-17 test over WebSocket: kind 1059 (gift wrap) is only
// served to its authenticated recipient (NIP-42): not in broad
// REQ, not in COUNT, not in live broadcast, not to another
// authenticated user. NIP-11 declares 17.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';
import 'nip42_test.dart' show auth;

void main() {
  test('NIP-17: 1059 only for its authenticated recipient', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip17_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ana = NostrKeys.generate(); // recipient
    final beto = NostrKeys.generate(); // third party
    final wrapper = NostrKeys.generate(); // disposable key

    Future<WsClient> connect() async =>
        WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final pub = await connect();
    final readerAna = await connect();
    final readerBeto = await connect();
    final anonymous = await connect();

    // Distinct content per wrap: with the same disposable key,
    // tags and content, two wraps in the same second give the same
    // id and the second gets in as duplicate without live broadcast
    // (flaky that appeared as the relay got faster).
    Event wrap(
      String to, [
      String content =
          'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    ]) => Event.create(
      wrapper,
      kind: 1059,
      content: content,
      tags: [
        ['p', to],
      ],
    );

    Future<void> publish(WsClient c, Event e) async {
      c.send(['EVENT', e.toJson()]);
      expect((await c.next())[2], isTrue);
    }

    Future<List<String>> reqUntilEose(
      WsClient c,
      String id,
      Map<String, dynamic> filter,
    ) async {
      c.send(['REQ', id, filter]);
      final ids = <String>[];
      while (true) {
        final m = await c.next();
        if (m[0] == 'AUTH') continue; // NIP-42 challenge
        if (m[0] == 'EOSE') break;
        if (m[0] == 'CLOSED') return ['CLOSED:${m[2]}'];
        ids.add((m[2] as Map)['id'] as String);
      }
      c.send(['CLOSE', id]);
      return ids;
    }

    Future<void> authenticate(WsClient c, NostrKeys keys) async {
      c.send([
        'REQ',
        'auth',
        {
          'kinds': [1059],
        },
      ]);
      final challenge = (await c.next())[1] as String;
      await c.next(); // CLOSED auth-required
      c.send(['AUTH', auth(keys, challenge).toJson()]);
      expect((await c.next())[2], isTrue);
    }

    final dm1 = wrap(ana.publicKey);
    await publish(pub, dm1);

    // Anonymous: neither asking 1059 nor with broad filter sees it.
    expect(
      await reqUntilEose(anonymous, 'a1', {
        'kinds': [1059],
      }),
      [startsWith('CLOSED:auth-required:')],
    );
    expect(await reqUntilEose(anonymous, 'a2', {}), isEmpty);

    // Beto authenticated but not recipient: does not see it.
    await authenticate(readerBeto, beto);
    expect(
      await reqUntilEose(readerBeto, 'b1', {
        'kinds': [1059],
      }),
      isEmpty,
    );

    // Ana authenticated: sees it; COUNT also only for her.
    await authenticate(readerAna, ana);
    expect(
      await reqUntilEose(readerAna, 'd1', {
        'kinds': [1059],
      }),
      [dm1.id],
    );
    readerAna.send([
      'COUNT',
      'c1',
      {
        'kinds': [1059],
      },
    ]);
    final count = await readerAna.next();
    expect((count[2] as Map)['count'], 1);
    readerBeto.send([
      'COUNT',
      'c2',
      {
        'kinds': [1059],
      },
    ]);
    expect(((await readerBeto.next())[2] as Map)['count'], 0);

    // Live broadcast: both subscribed, only Ana receives it.
    readerAna.send([
      'REQ',
      'vivo-ana',
      {
        'kinds': [1059],
      },
    ]);
    expect((await readerAna.next())[0], 'EVENT'); // stored dm1
    expect((await readerAna.next())[0], 'EOSE');
    readerBeto.send([
      'REQ',
      'vivo-beto',
      {
        'kinds': [1059],
      },
    ]);
    expect((await readerBeto.next())[0], 'EOSE');
    final dm2 = wrap(
      ana.publicKey,
      'AgEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    );
    await publish(pub, dm2);
    final liveReceived = await readerAna.next();
    expect(liveReceived[0], 'EVENT');
    expect((liveReceived[2] as Map)['id'], dm2.id);
    // Beto received nothing: his next message is a REQ response.
    expect(
      await reqUntilEose(readerBeto, 'b2', {
        'kinds': [1],
      }),
      isEmpty,
    );

    final http = HttpClient();
    final response = await (await http.get(
      '127.0.0.1',
      relay.port,
      '/',
    )).close();
    final info = jsonDecode(await response.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(17));

    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
