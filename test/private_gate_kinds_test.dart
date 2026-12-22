/// The private-events gate narrows by the filter's kinds
/// (sqlite_gates.dart, privateGate): clauses for kinds the
/// filter excludes are dropped, no private kind admitted
/// means no gate at all, and anonymous with only private
/// kinds admitted matches nothing. Every shape must serve
/// exactly the rows the full gate served.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('private gate narrowed by filter kinds serves the same rows', () async {
    final dir = await Directory.systemTemp.createTemp('gate_kinds');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final ana = hexOf('ana');
    final bob = hexOf('bob');
    final eve = hexOf('eve');
    Event ev(
      String name,
      int kind,
      String author, {
      List<List<String>> tags = const [],
    }) => Event(
      id: hexOf(name),
      pubkey: author,
      createdAt: 1700000000,
      kind: kind,
      tags: tags,
      content: name,
      sig: hexOf('sig-$name') + hexOf('sig2-$name'),
    );
    store.save(ev('note', 1, ana));
    store.save(
      ev(
        'dm',
        4,
        ana,
        tags: [
          ['p', bob],
        ],
      ),
    );
    store.save(
      ev(
        'wrap',
        1059,
        eve,
        tags: [
          ['p', bob],
        ],
      ),
    );
    store.save(ev('appdata', 78, ana));
    store.save(ev('draft', 31234, bob));

    List<String> names(List<int>? kinds, Set<String> auth) {
      final r = store.queryWithMore([
        Filter({if (kinds != null) 'kinds': kinds, 'limit': 10}),
      ], authenticated: auth);
      return [for (final e in r.events) e.content]..sort();
    }

    // No private kind admitted: public rows for everyone.
    expect(names([1], const {}), ['note']);
    expect(names([1], {ana}), ['note']);
    // Only private kinds, anonymous: nothing.
    expect(names([4, 1059, 78], const {}), isEmpty);
    expect(names([1059], const {}), isEmpty);
    // Single private kind, each clause on its own.
    expect(names([1059], {bob}), ['wrap']);
    expect(names([1059], {ana}), isEmpty);
    expect(names([4], {ana}), ['dm']);
    expect(names([4], {bob}), ['dm']);
    expect(names([4], {eve}), isEmpty);
    expect(names([78, 31234], {ana}), ['appdata']);
    expect(names([78, 31234], {bob}), ['draft']);
    // Mixed public and private kinds.
    expect(names([1, 1059], const {}), ['note']);
    expect(names([1, 1059], {bob}), ['note', 'wrap']);
    expect(names([1, 4, 78], {ana}), ['appdata', 'dm', 'note']);
    expect(names([1, 4, 78], {eve}), ['note']);
    // No kinds at all: the full gate, unchanged.
    expect(names(null, const {}), ['note']);
    expect(names(null, {bob}), ['dm', 'draft', 'note', 'wrap']);
    // Empty kinds matches nothing, gate or not.
    expect(names([], {ana}), isEmpty);

    // COUNT narrows by the union only when every filter
    // names its kinds; both shapes count the same.
    int count(List<List<int>?> kindLists, Set<String> auth) => store.count([
      for (final kinds in kindLists)
        Filter({if (kinds != null) 'kinds': kinds}),
    ], authenticated: auth);
    expect(
      count([
        [1],
      ], const {}),
      1,
    );
    expect(
      count([
        [1059],
      ], const {}),
      0,
    );
    expect(
      count(
        [
          [1059],
        ],
        {bob},
      ),
      1,
    );
    expect(
      count(
        [
          [1],
          [1059],
        ],
        {bob},
      ),
      2,
    );
    expect(
      count([
        [1],
        [1059],
      ], const {}),
      1,
    );
    expect(
      count(
        [
          null,
          [1059],
        ],
        {bob},
      ),
      4,
    );
    expect(count([[]], {ana}), 0);

    // Negentropy records take the same narrowed gate.
    List<String> recordIds(List<int> kinds, Set<String> auth) => [
      for (final r in store.records(
        Filter({'kinds': kinds}),
        limit: 10,
        authenticated: auth,
      ))
        r.$2,
    ];
    expect(recordIds([1], const {}), [hexOf('note')]);
    expect(recordIds([1059], const {}), isEmpty);
    expect(recordIds([1059], {bob}), [hexOf('wrap')]);
    expect(recordIds([78], {eve}), isEmpty);
  });
}
