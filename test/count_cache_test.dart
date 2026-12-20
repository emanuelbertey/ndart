/// Exact count cache (count in sqlite_store.dart):
/// repeating the same COUNT with no writes does not rescan, but
/// any write —save, NIP-09 deletion, NIP-62 vanish,
/// NIP-40 purge, direct DELETE like NIP-86 RPC/NIP-29 group or
/// another connection on the same database— shows in the next
/// count. Authenticated and hidden groups are distinct keys.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

void main() {
  test('cached count is invalidated by every write', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache');
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var ts = now - 1000;
    Event note(NostrKeys c, String text,
            {int kind = 1, List<List<String>> tags = const []}) =>
        Event.create(c,
            kind: kind, content: text, tags: tags, createdAt: ts++);
    int countKind1() => store.count([
          Filter({
            'kinds': [1]
          })
        ]);

    final n1 = note(ana, 'uno');
    final n2 = note(ana, 'dos');
    store.save(n1);
    store.save(n2);
    expect(countKind1(), 2);
    expect(countKind1(), 2); // repeated: cache

    // Duplicate: does not write, the count stays.
    expect(store.save(n1), isFalse);
    expect(countKind1(), 2);

    // Saving new invalidates.
    final n3 = note(beto, 'tres');
    store.save(n3);
    expect(countKind1(), 3);
    expect(countKind1(), 3);

    // NIP-09 deletion invalidates.
    final deleted = note(ana, '', kind: 5, tags: [
      ['e', n1.id]
    ]);
    expect(store.applyDeletion(deleted), isNull);
    expect(countKind1(), 2);

    // Direct DELETE on the same connection (NIP-86 RPC,
    // NIP-29 moderation) invalidates too.
    store.db.execute('DELETE FROM events WHERE id = ?', [n2.id]);
    expect(countKind1(), 1);

    // Another connection on the same database (data_version).
    final other = SqliteStore.open(path);
    other.save(note(beto, 'desde otra conexión'));
    expect(countKind1(), 2);
    other.close();

    // NIP-40 purge: expires and the count drops without saving anything.
    store.save(note(ana, 'efímera', tags: [
      ['expiration', '${now + 60}']
    ]));
    expect(countKind1(), 3);
    expect(store.purgeExpired(now + 61), 1);
    expect(countKind1(), 2);

    // NIP-62 vanish invalidates.
    expect(store.applyVanish(beto.publicKey, now), greaterThan(0));
    expect(countKind1(), 0);

    store.close();
    await dir.delete(recursive: true);
  });

  test('authenticated and hidden groups do not share a count', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache2');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Kind 78 app data: only its authenticated owner counts it.
    store.save(
        Event.create(ana, kind: 78, content: 'privado', createdAt: now - 10));
    // Private group message: h=grupo1 hidden from anonymous.
    store.save(Event.create(ana,
        kind: 9,
        content: 'en grupo',
        tags: [
          ['h', 'grupo1']
        ],
        createdAt: now - 9));
    final all = [Filter({})];
    expect(store.count(all), 1); // only the group one, without hiding
    expect(store.count(all, authenticated: {ana.publicKey}), 2);
    expect(store.count(all), 1); // the cache does not mix keys
    expect(store.count(all, hideGroups: {'grupo1'}), 0);
    expect(
        store.count(all,
            authenticated: {ana.publicKey}, hideGroups: {'grupo1'}),
        1);
    expect(store.count(all), 1);
    store.close();
    await dir.delete(recursive: true);
  });
}
