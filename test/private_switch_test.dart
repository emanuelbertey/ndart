/// [server] private switch: true (default) keeps private
/// kinds behind AUTH; false serves, counts, broadcasts
/// and accepts them without AUTH (development and fair
/// benchmarking, forced by the executable --dev flag).
import 'dart:convert';
import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay_config.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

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
    final rt = await levantar(config: const RelayConfig(privateEvents: false));
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sub = await rt.conectar();
    final pub = await rt.conectar();
    final anon = await rt.conectar();

    // Live subscription on a private kind, unauthenticated.
    sub.enviar([
      'REQ',
      'live',
      {
        'kinds': [30078]
      }
    ]);
    var m = await sub.siguiente();
    expect(m[0], 'EOSE');

    // App data accepted from its author without AUTH and
    // broadcast live to the unauthenticated subscriber.
    final ajustes = Event.create(ana,
        kind: 30078,
        content: jsonEncode({'tema': 'oscuro'}),
        tags: [
          ['d', 'miapp:ajustes']
        ],
        createdAt: now);
    final ok = await publicar(pub, ajustes);
    expect(ok[2], isTrue, reason: '$ok');
    m = await sub.siguiente();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], ajustes.id);

    // Stored private event served and counted anonymously.
    final r = await pedir(anon, 'q-anon', {
      'kinds': [30078]
    });
    expect(r.eventos.map((e) => e['id']), [ajustes.id]);
    anon.enviar([
      'COUNT',
      'c-anon',
      {
        'kinds': [30078]
      }
    ]);
    m = await anon.siguiente();
    expect(m[0], 'COUNT');
    expect((m[2] as Map)['count'], 1);
  });

  test('private=true (default): same flow still needs AUTH', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.conectar();
    final ajustes = Event.create(ana,
        kind: 30078,
        content: '{}',
        tags: [
          ['d', 'miapp:ajustes']
        ],
        createdAt: now);
    final ok = await publicar(c, ajustes);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));
    final r = await pedir(c, 'q-anon', {
      'kinds': [30078]
    });
    expect(r.eventos, isEmpty);
    expect(r.eose[0], 'CLOSED');
  });
}
