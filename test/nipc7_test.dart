// NIP-C7 test over WebSocket: kind 9 chat between users,
// reply with q tag, kinds[9] history, #q filter (replies
// to a parent), #h filter (channel), live broadcast, rejection of
// empty kind 9 and malformed q tag, C7 declaration in NIP-11.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('NIP-C7: kind 9 chat with q replies and h channel', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nipc7_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final ana = WsClient(await WebSocket.connect(url));
    final beto = WsClient(await WebSocket.connect(url));
    final keysAna = NostrKeys.generate();
    final keysBeto = NostrKeys.generate();

    Future<List<dynamic>> publish(WsClient c, Event e) async {
      c.send(['EVENT', e.toJson()]);
      return c.next();
    }

    Future<List<Map>> reqUntilEose(WsClient c, String id, Map filter) async {
      c.send(['REQ', id, filter]);
      final events = <Map>[];
      while (true) {
        final m = await c.next();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT', reason: '$m');
        events.add(m[2] as Map);
      }
      c.send(['CLOSE', id]);
      return events;
    }

    // Beto listens to the chat live, only kind 9 from the general channel.
    beto.send([
      'REQ',
      'chat',
      {
        'kinds': [9],
        '#h': ['general'],
      },
    ]);
    expect((await beto.next())[0], 'EOSE');

    final hello = Event.create(
      keysAna,
      kind: 9,
      content: 'hola chat',
      tags: [
        ['h', 'general'],
      ],
    );
    expect((await publish(ana, hello))[2], isTrue);
    final liveReceived = await beto.next();
    expect(liveReceived[0], 'EVENT');
    expect((liveReceived[2] as Map)['content'], 'hola chat');
    print('live kind 9: ${(liveReceived[2] as Map)['content']}');

    // C7 reply: another kind 9 quoting the parent with q tag.
    final response = Event.create(
      keysBeto,
      kind: 9,
      content: 'nostr:nevent1ejemplo\nhola ana',
      tags: [
        ['h', 'general'],
        ['q', hello.id, url, keysAna.publicKey],
      ],
    );
    // Beto also receives his own message through the subscription;
    // the OK and the EVENT can arrive in any order.
    beto.send(['EVENT', response.toJson()]);
    final messages = [await beto.next(), await beto.next()];
    expect(
      messages.any((m) => m[0] == 'OK' && m[2] == true),
      isTrue,
      reason: '$messages',
    );
    expect(
      messages.any(
        (m) => m[0] == 'EVENT' && (m[2] as Map)['id'] == response.id,
      ),
      isTrue,
      reason: '$messages',
    );
    print('q reply to ${hello.id.substring(0, 8)} accepted and broadcast');

    // Another channel does not mix.
    final other = Event.create(
      keysAna,
      kind: 9,
      content: 'canal privado',
      tags: [
        ['h', 'privado'],
      ],
    );
    expect((await publish(ana, other))[2], isTrue);

    // Channel history and replies to a parent by #q.
    final history = await reqUntilEose(ana, 'hist', {
      'kinds': [9],
      '#h': ['general'],
    });
    expect(
      history.map((e) => e['content']),
      containsAll(['hola chat', 'nostr:nevent1ejemplo\nhola ana']),
    );
    expect(history.length, 2);
    print('history #h=general: ${history.map((e) => e['content'])}');

    final responses = await reqUntilEose(ana, 'resp', {
      'kinds': [9],
      '#q': [hello.id],
    });
    expect(responses.map((e) => e['id']), [response.id]);
    print('filter #q -> ${responses.length} reply');

    // C7 rejections: empty and malformed q.
    final empty = Event.create(keysAna, kind: 9, content: '   ');
    final okEmpty = await publish(ana, empty);
    expect(okEmpty[2], isFalse, reason: '$okEmpty');
    print('empty kind 9 -> $okEmpty');

    final qBad = Event.create(
      keysAna,
      kind: 9,
      content: 'respuesta rota',
      tags: [
        ['q', 'no-es-hex'],
      ],
    );
    final okQBad = await publish(ana, qBad);
    expect(okQBad[2], isFalse, reason: '$okQBad');
    print('malformed q tag -> $okQBad');

    // NIP-11: numeric supported_nips without C7, separate extension.
    final http = HttpClient();
    final request = await http.get('127.0.0.1', relay.port, '/');
    final info = jsonDecode(
      await (await request.close()).transform(utf8.decoder).join(),
    );
    print(
      'NIP-11 supported_nips: ${info['supported_nips']} '
      'extensiones: ${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('C7'));

    await ana.ws.close();
    await beto.ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
