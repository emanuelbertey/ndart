/// The NIP-29 groups gate fragment is one of three constant
/// strings (messages only, metadata only, both): it names no
/// group, the hidden ids travel through the materialized
/// temporary table. Distinct hidden sets therefore share a
/// fragment, and what must never share is the gating itself:
/// alternating sets that hide the message's group, the
/// metadata's group, both or neither must each serve exactly
/// their own rows, on the byte path and in COUNT.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(String name, int kind, List<List<String>> tags) => Event(
  id: hexOf(name),
  pubkey: hexOf('author-groups-gate'),
  createdAt: 1700000000,
  kind: kind,
  tags: tags,
  content: 'content $name',
  sig: hexOf('sig-$name') + hexOf('sig2-$name'),
);

void main() {
  test('groups gate: shared fragment, per-set gating', () async {
    final dir = await Directory.systemTemp.createTemp('groups_gate');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    store.save(
      ev('msg-a', 9, [
        ['h', 'group-a'],
      ]),
    );
    store.save(
      ev('meta-a', 39000, [
        ['d', 'group-a'],
      ]),
    );
    final all = Filter({'limit': 10});

    List<String> ids({
      Set<String> hide = const {},
      Set<String> hideMeta = const {},
    }) => [
      for (final e
          in store
              .queryBytesWithMore(
                [all],
                hideGroups: hide,
                hideGroupMetadata: hideMeta,
              )
              .events)
        e.id,
    ]..sort();
    final both = [hexOf('meta-a'), hexOf('msg-a')]..sort();

    // Two rounds: the second proves switching the
    // materialized table back and forth under the same
    // shared fragments keeps gating per set.
    for (var round = 0; round < 2; round++) {
      expect(ids(), both);
      expect(ids(hide: {'group-a'}), [hexOf('meta-a')]);
      expect(ids(hideMeta: {'group-a'}), [hexOf('msg-a')]);
      expect(ids(hide: {'group-a'}, hideMeta: {'group-a'}), isEmpty);
      // Sets hiding other groups share the fragments but
      // must not hide these rows.
      expect(ids(hide: {'group-b', 'group-c'}), both);
      expect(ids(hideMeta: {'group-b'}), both);
      expect(ids(hide: {'group-b'}, hideMeta: {'group-a'}), [hexOf('msg-a')]);
      expect(store.count([all], hideGroups: {'group-a'}), 1);
      expect(store.count([all], hideGroupMetadata: {'group-a'}), 1);
      expect(
        store.count(
          [all],
          hideGroups: {'group-a'},
          hideGroupMetadata: {'group-a'},
        ),
        0,
      );
      expect(store.count([all], hideGroups: {'group-b'}), 2);
    }
  });
}
