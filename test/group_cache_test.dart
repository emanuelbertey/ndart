// LRU caps of the GLOBAL group cache (banco/bench_cache_grupos.dart):
// fake `h` ids and new authenticated sets cannot grow memory
// without limit — not even by multiplying sessions, the cap is
// one per store and scales with RELAY_RAM_MB — and evicting
// does not break the real state: the private group is rebuilt
// from SQLite when it comes back.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip29_group.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/session.dart';
import 'package:test/test.dart';

String hexOf(String seed) => seed.codeUnits
    .fold(0, (a, b) => a * 31 + b)
    .toRadixString(16)
    .padLeft(64, '0')
    .substring(0, 64);

void main() {
  test('group cache and hiddenGroups stay bounded and coherent', () async {
    final dir = await Directory.systemTemp.createTemp('group_cache');
    addTearDown(() => dir.delete(recursive: true));
    // Small budget of its own (groups cache 1 MB): the flood
    // exceeds the bytes and the LRU evicts the oldest.
    final config = RelayConfig(groupsCacheMb: 1);
    final store = SqliteStore.open('${dir.path}/relay.db', config);
    // Close before deleting: on Windows the open SQLite blocks
    // deleting the temp dir (errno 32). addTearDown callbacks
    // run in reverse order: this one is registered after the
    // delete above, so it runs before it.
    addTearDown(store.close);
    final session = Session(store, verificationWorkers: 0, config: config);
    // Second session on the same store: it shares the global
    // cache, it does not get one per connection.
    final other = Session(store, verificationWorkers: 0, config: config);
    expect(identical(other.globalGroupCache, session.globalGroupCache), isTrue);
    final admin = hexOf('admin');
    store.save(
      Event(
        id: hexOf('create-group'),
        pubkey: admin,
        createdAt: 1700000000,
        kind: 9007,
        tags: const [
          ['h', 'club'],
          ['private'],
          ['hidden'],
        ],
        content: '',
        sig: hexOf('sig') + hexOf('sig2'),
      ),
    );
    expect(groupState(session, 'club')?.isPrivate, isTrue);
    expect(hiddenGroups(session, const {}).messages, {'club'});

    // Flood of fake ids (the h tag of any EVENT) and of
    // authenticated sets (each REQ from a new user).
    for (var i = 0; i < 20000; i++) {
      // Alternating sessions: the global budget caps the same.
      expect(groupState(i.isEven ? session : other, 'fake-$i'), isNull);
    }
    expect(
      session.groupCache.bytes,
      lessThanOrEqualTo(config.groupBytes * 3 ~/ 4),
    );
    expect(session.groupCache.length, lessThan(20000));
    for (var i = 0; i < 5000; i++) {
      expect(hiddenGroups(other, {hexOf('user-$i')}).messages, {'club'});
    }
    expect(
      session.globalGroupCache.hidden.bytes,
      lessThanOrEqualTo(config.groupBytes ~/ 4),
    );

    // After eviction, the real group rebuilds the same and the
    // member keeps seeing what anonymous does not.
    final club = groupState(session, 'club');
    expect(club?.isPrivate, isTrue);
    expect(club?.members, contains(admin));
    expect(hiddenGroups(session, {admin}).messages, isEmpty);
    expect(hiddenGroups(session, const {}).messages, {'club'});
  });
}
