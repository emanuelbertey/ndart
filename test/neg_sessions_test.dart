// Cap on Negentropy records retained per connection across
// all sessions (limits.dart, maxNegRecordsPerConnection):
// without it, 20 sessions x 50,000 records retained ~109 MiB per
// connection (banco/bench_neg_sesiones.py).
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('negentropy budget per connection: sum, replace and close', () async {
    final dir = await Directory.systemTemp.createTemp('relay_neg_sessions');
    final store = SqliteStore.open('${dir.path}/relay.db');
    void seed(int from, int count, int kind) {
      for (var i = 0; i < count; i++) {
        store.save(
          Event(
            id: (from + i).toRadixString(16).padLeft(64, '0'),
            pubkey: 'a' * 64,
            createdAt: 1700000000 + from + i,
            kind: kind,
            tags: const [],
            content: 'evento ${from + i}',
            sig: 'b' * 128,
          ),
        );
      }
    }

    seed(0, 10, 1);
    seed(100, 6, 2);
    // Small budget to avoid seeding 50,000: 10 + 5 get in,
    // 10 + 6 do not.
    final relay = RelayNostr(store, negRecordsCap: 15);
    await relay.listen(port: 0);
    final cli = WsClient(
      await WebSocket.connect('ws://127.0.0.1:${relay.port}'),
    );
    final startAt = bytesToHex(Negentropy([]).initiate());

    Future<List<dynamic>> open(String sub, Map<String, dynamic> filter) {
      cli.send(['NEG-OPEN', sub, filter, startAt]);
      return cli.next();
    }

    // First session: 10 records retained.
    var m = await open('s1', {
      'kinds': [1],
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Second with 6: over budget (5 remain) and the
    // NEG-ERR declares that available maximum.
    m = await open('s2', {
      'kinds': [2],
    });
    expect(m[0], 'NEG-ERR', reason: '$m');
    expect(m[2] as String, startsWith('blocked:'));
    expect(m[3], 5);
    // The same session bounded to 5 by until does get in: total 15.
    m = await open('s2', {
      'kinds': [2],
      'until': 1700000104,
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Budget full: another session, even small, does not get in.
    m = await open('s3', {
      'kinds': [2],
      'until': 1700000100,
    });
    expect(m[0], 'NEG-ERR', reason: '$m');
    expect(m[3], 0);
    // Replacing s1 frees its 10 before counting: gets in anyway.
    m = await open('s1', {
      'kinds': [1],
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Closing s2 frees 5: s3 with 1 record now gets in.
    cli.send(['NEG-CLOSE', 's2']);
    m = await open('s3', {
      'kinds': [2],
      'until': 1700000100,
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Another connection has its own budget.
    final other = WsClient(
      await WebSocket.connect('ws://127.0.0.1:${relay.port}'),
    );
    other.send([
      'NEG-OPEN',
      'x1',
      {
        'kinds': [1],
      },
      startAt,
    ]);
    m = await other.next();
    expect(m[0], 'NEG-MSG', reason: '$m');
    await cli.ws.close();
    await other.ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
