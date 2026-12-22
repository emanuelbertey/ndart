/// NIP-65/66 self-publication governed by auto_push: with
/// false (default) nothing goes out to the local seed even
/// with URL and seeds configured; with true the seed gets
/// the 10002, 30166 and 10166 signed by the relay identity
/// (valid signature, d/r = its URL), and without an own URL
/// it does not publish. Config: the TOML [publication]
/// section and the RELAY_AUTO_PUSH environment override the
/// off default.
library;

import 'dart:io';

import 'package:ndart/relay_config.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('config [publication]: off default, TOML and environment', () async {
    expect(const RelayConfig().autoPush, isFalse);
    final dir = await Directory.systemTemp.createTemp('pub_config');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/relay.toml');
    await f.writeAsString('''
[server]
url = "wss://relay.example.com"
[publication]
auto_push = true
relays = ["wss://relay.example.com", "no-es-url", "ws://127.0.0.1:7777"]
interval_seconds = 60
''');
    final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
    expect(c.autoPush, isTrue);
    expect(c.publicationRelays, [
      'wss://relay.example.com',
      'ws://127.0.0.1:7777',
    ]);
    expect(c.publicationIntervalSeconds, 60);
    expect(warnings.join(), contains('no-es-url'));
    final (off, _) = RelayConfig.load(
      path: f.path,
      environment: {'RELAY_AUTO_PUSH': 'false'},
    );
    expect(off.autoPush, isFalse);
  });

  test('auto_push=false: nothing goes out; true: signed '
      '10002/30166/10166 reach the seed', () async {
    final seed = await start();
    addTearDown(seed.close);
    const ownUrl = 'wss://relay.example.com';

    // Off: URL and seed configured, but it does not publish.
    final off = await start(
      config: RelayConfig(
        publicUrl: ownUrl,
        autoPush: false,
        publicationRelays: [seed.url],
        publicationIntervalSeconds: 1,
      ),
    );
    addTearDown(off.close);
    expect(off.relay.publication.active, isFalse);
    expect(off.relay.publication.selfEvents(), isEmpty);
    expect(await off.relay.publication.publishNow(), 0);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final seedReader = await seed.connect();
    var request = await reqUntilEose(seedReader, 'q0', {
      'kinds': [10002, 30166, 10166],
      'authors': [off.identity.publicKey],
    });
    expect(request.events, isEmpty);

    // On: publishes to the seed at startup.
    final on = await start(
      config: RelayConfig(
        publicUrl: ownUrl,
        autoPush: true,
        publicationRelays: [seed.url],
        publicationIntervalSeconds: 3600,
      ),
    );
    addTearDown(on.close);
    expect(on.relay.publication.active, isTrue);
    List<Map<String, dynamic>> events = const [];
    for (var i = 0; i < 50 && events.length < 3; i++) {
      request = await reqUntilEose(seedReader, 'q$i', {
        'kinds': [10002, 30166, 10166],
        'authors': [on.identity.publicKey],
      });
      events = request.events;
      if (events.length < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    expect(events.map((e) => e['kind']).toSet(), {10002, 30166, 10166});
    for (final raw in events) {
      final e = Event.fromJson(raw)!;
      expect(e.pubkey, on.identity.publicKey);
      expect(e.validate(), isNull, reason: 'signature kind ${e.kind}');
    }
    final list = events.singleWhere((e) => e['kind'] == 10002);
    expect(list['tags'], [
      ['r', ownUrl],
    ]);
    final discovery = events.singleWhere((e) => e['kind'] == 30166);
    final tags = (discovery['tags'] as List).cast<List<dynamic>>();
    expect(tags.first, ['d', ownUrl]);
    expect(tags, contains(equals(['n', 'clearnet'])));
    expect(tags, contains(equals(['N', '65'])));
    expect(tags, contains(equals(['N', '66'])));
    final announcement = events.singleWhere((e) => e['kind'] == 10166);
    expect((announcement['tags'] as List).first, ['frequency', '3600']);
  });

  test('auto_push=true without own URL: does not publish', () async {
    final seed = await start();
    addTearDown(seed.close);
    final noUrl = await start(
      config: RelayConfig(
        autoPush: true,
        publicationRelays: [seed.url],
        publicationIntervalSeconds: 1,
      ),
    );
    addTearDown(noUrl.close);
    expect(noUrl.relay.publication.active, isFalse);
    expect(await noUrl.relay.publication.publishNow(), 0);
  });
}
