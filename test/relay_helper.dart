/// Shared help for the new WS tests (62/67/43/77/86):
/// starts a relay on an ephemeral port with temporary SQLite.
library;

import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/event.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/relay.dart';

import 'ws_client.dart';

class RelayTest {
  RelayTest(this.dir, this.store, this.relay, this.identity);
  final Directory dir;
  final SqliteStore store;
  final RelayNostr relay;
  final RelayIdentity identity;

  int get port => relay.port;
  String get url => 'ws://127.0.0.1:$port';

  Future<WsClient> connect() async => WsClient(await WebSocket.connect(url));

  Future<Map<String, dynamic>> info11() async {
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port/'));
    final resp = await req.close();
    final text = await resp.transform(utf8.decoder).join();
    client.close();
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<void> close() async {
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  }
}

Future<RelayTest> start({
  Set<String> admins = const {},
  String? publicUrl,
  int minPowDifficulty = 0,
  int pendingClaimsCap = 1000,
  RelayConfig? config,
}) async {
  final dir = await Directory.systemTemp.createTemp('relay_test');
  final store = SqliteStore.open('${dir.path}/relay.db', config);
  final identity = RelayIdentity.loadOrCreate('${dir.path}/id.key');
  final relay = RelayNostr(
    store,
    identity: identity,
    admins: admins,
    publicUrl: publicUrl,
    minPowDifficulty: minPowDifficulty,
    pendingClaimsCap: pendingClaimsCap,
    config: config,
  );
  await relay.listen(port: 0);
  return RelayTest(dir, store, relay, identity);
}

/// Publishes and returns the OK (skips a prior AUTH if it came).
Future<List<dynamic>> publish(WsClient c, Event e) async {
  c.send(['EVENT', e.toJson()]);
  var m = await c.next();
  if (m[0] == 'AUTH') m = await c.next();
  return m;
}

/// REQ until EOSE: returns events and the complete EOSE.
Future<({List<Map<String, dynamic>> events, List<dynamic> eose})> reqUntilEose(
  WsClient c,
  String id,
  Map<String, dynamic> filter,
) async {
  c.send(['REQ', id, filter]);
  final events = <Map<String, dynamic>>[];
  while (true) {
    final m = await c.next();
    if (m[0] == 'AUTH') continue;
    if (m[0] == 'EOSE') {
      c.send(['CLOSE', id]);
      return (events: events, eose: m);
    }
    if (m[0] == 'CLOSED') {
      return (events: events, eose: m);
    }
    events.add((m[2] as Map).cast<String, dynamic>());
  }
}

/// Authenticates NIP-42: requests 1059 to trigger the challenge.
Future<void> authenticate(WsClient c, NostrKeys keys) async {
  c.send([
    'REQ',
    'auth-${keys.publicKey.substring(0, 8)}',
    {
      'kinds': [1059],
    },
  ]);
  final challenge = (await c.next())[1] as String;
  await c.next(); // CLOSED auth-required
  final auth = Event.create(
    keys,
    kind: 22242,
    content: '',
    tags: [
      ['relay', 'ws://127.0.0.1'],
      ['challenge', challenge],
    ],
  );
  c.send(['AUTH', auth.toJson()]);
  final ok = await c.next();
  if (ok[2] != true) throw StateError('AUTH rechazado: $ok');
}
