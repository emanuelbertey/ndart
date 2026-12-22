// [server] private switch: true (default) keeps private
// kinds behind AUTH; false serves, counts, broadcasts
// and accepts them without AUTH (development and fair
// benchmarking, forced by the executable --dev flag).
import 'dart:convert';
import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay_config.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('TOML private: default true, false, alias, invalid', () async {
    final dir = await Directory.systemTemp.createTemp('private_toml');
    addTearDown(() => dir.delete(recursive: true));
    (RelayConfig, List<String>) load(String toml) {
      final f = File('${dir.path}/relay.toml')..writeAsStringSync(toml);
      return RelayConfig.load(path: f.path, environment: const {});
    }

    expect(load('[server]\n').$1.privateEvents, isTrue);
    expect(load('[server]\nprivate = true\n').$1.privateEvents, isTrue);
    expect(load('[server]\nprivate = false\n').$1.privateEvents, isFalse);
    expect(load('[servidor]\nprivado = false\n').$1.privateEvents, isFalse);
    final (bad, warnings) = load('[server]\nprivate = "no"\n');
    expect(bad.privateEvents, isTrue);
    expect(warnings.join(' '), contains('private'));
  });

  test('private=false: publish, REQ, COUNT and live without AUTH', () async {
    final rt = await start(config: const RelayConfig(privateEvents: false));
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sub = await rt.connect();
    final pub = await rt.connect();
    final anon = await rt.connect();

    // Live subscription on a private kind, unauthenticated.
    sub.send([
      'REQ',
      'live',
      {
        'kinds': [30078],
      },
    ]);
    var m = await sub.next();
    expect(m[0], 'EOSE');

    // App data accepted from its author without AUTH and
    // broadcast live to the unauthenticated subscriber.
    final settings = Event.create(
      ana,
      kind: 30078,
      content: jsonEncode({'tema': 'oscuro'}),
      tags: [
        ['d', 'miapp:ajustes'],
      ],
      createdAt: now,
    );
    final ok = await publish(pub, settings);
    expect(ok[2], isTrue, reason: '$ok');
    m = await sub.next();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], settings.id);

    // Stored private event served and counted anonymously.
    final r = await reqUntilEose(anon, 'q-anon', {
      'kinds': [30078],
    });
    expect(r.events.map((e) => e['id']), [settings.id]);
    anon.send([
      'COUNT',
      'c-anon',
      {
        'kinds': [30078],
      },
    ]);
    m = await anon.next();
    expect(m[0], 'COUNT');
    expect((m[2] as Map)['count'], 1);
  });

  test('--dev only: gift wrap with invalid NIP-44 payload is stored, '
      'served and broadcast; private=false alone still rejects it', () async {
    final wrapper = NostrKeys.generate();
    final recipient = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Synthetic wrap, like the Magnitude bench dataset:
    // signed correctly, p recipient present, but the
    // content is not a NIP-44 v2 payload.
    final wrap = Event.create(
      wrapper,
      kind: 1059,
      content: 'synthetic bench payload, not nip44',
      tags: [
        ['p', recipient.publicKey],
      ],
      createdAt: now,
    );

    // private = false without --dev: validation unchanged.
    final plain = await start(
      config: const RelayConfig(privateEvents: false, wsWorkers: 1),
    );
    addTearDown(plain.close);
    final c1 = await plain.connect();
    final rejected = await publish(c1, wrap);
    expect(rejected[2], isFalse, reason: '$rejected');
    expect(rejected[3], contains('NIP-44'));

    // --dev (private=false + devMode): accepted, stored,
    // returned by REQ and delivered live.
    final dev = await start(
      config: const RelayConfig(
        privateEvents: false,
        devMode: true,
        wsWorkers: 1,
      ),
    );
    addTearDown(dev.close);
    final sub = await dev.connect();
    sub.send([
      'REQ',
      'live',
      {
        'kinds': [1059],
      },
    ]);
    var m = await sub.next();
    expect(m[0], 'EOSE');
    final pub = await dev.connect();
    final ok = await publish(pub, wrap);
    expect(ok[2], isTrue, reason: '$ok');
    m = await sub.next();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], wrap.id);
    final anon = await dev.connect();
    final r = await reqUntilEose(anon, 'q-wrap', {
      'kinds': [1059],
    });
    expect(r.events.map((e) => e['id']), [wrap.id]);
  });

  test('private=true (default): same flow still needs AUTH', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.connect();
    final settings = Event.create(
      ana,
      kind: 30078,
      content: '{}',
      tags: [
        ['d', 'miapp:ajustes'],
      ],
      createdAt: now,
    );
    final ok = await publish(c, settings);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));
    final r = await reqUntilEose(c, 'q-anon', {
      'kinds': [30078],
    });
    expect(r.events, isEmpty);
    expect(r.eose[0], 'CLOSED');
  });
}
