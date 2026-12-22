// Coherence of the hidden-group cache (hiddenGroups + the
// SQL gate with its temp table, banco/bench_grupos.py): the
// result cached per authenticated set and the materialized
// temp table must follow the real state when the group opens
// or closes with edit-metadata 9002, and alternating
// anonymous/member/non-member must not mix the sets.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

void main() {
  test('hidden groups: cache follows private/hidden and membership', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // admin and member
    final beto = NostrKeys.generate(); // authenticated non-member
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var dt = 0;
    Event ev(
      NostrKeys who,
      int kind,
      String content,
      List<List<String>> tags,
    ) => Event.create(
      who,
      kind: kind,
      content: content,
      tags: tags,
      createdAt: now + (dt++),
    );
    const group = 'club-oculto';

    final cAna = await rt.connect();
    await authenticate(cAna, ana);
    final cBeto = await rt.connect();
    await authenticate(cBeto, beto);
    final cAnon = await rt.connect();

    var ok = await publish(
      cAna,
      ev(ana, 9007, '', [
        ['h', group],
        ['name', 'Club Oculto'],
        ['private'],
        ['hidden'],
      ]),
    );
    expect(ok[2], isTrue, reason: '$ok');
    final chat = ev(ana, 9, 'secreto del club', [
      ['h', group],
    ]);
    ok = await publish(cAna, chat);
    expect(ok[2], isTrue, reason: '$ok');

    Future<int> howMany(WsClient c, String id) async {
      final r = await reqUntilEose(c, id, {
        'kinds': [9],
        '#h': [group],
      });
      return r.events.length;
    }

    Future<int> metadata(WsClient c, String id) async {
      final r = await reqUntilEose(c, id, {
        'kinds': [39000],
        '#d': [group],
      });
      return r.events.length;
    }

    Future<int> count(WsClient c) async {
      c.send([
        'COUNT',
        'conteo',
        {
          'kinds': [9],
          '#h': [group],
        },
      ]);
      final m = await c.next();
      expect(m[0], 'COUNT');
      return (m[2] as Map)['count'] as int;
    }

    // Private+hidden: only the authenticated member sees chat
    // and metadata; anonymous and non-member do not, not even
    // when counting. Repeating while alternating exercises the
    // cache and the temp table.
    for (var lap = 0; lap < 2; lap++) {
      expect(await howMany(cAnon, 'anon$lap'), 0);
      expect(await metadata(cAnon, 'anon-meta$lap'), 0);
      expect(await count(cAnon), 0);
      expect(await howMany(cBeto, 'beto$lap'), 0);
      expect(await howMany(cAna, 'ana$lap'), 1);
      expect(await metadata(cAna, 'ana-meta$lap'), 1);
      expect(await count(cAna), 1);
    }

    // Open the group (9002 without private/hidden): the cache
    // is invalidated and anonymous now sees chat and metadata.
    ok = await publish(
      cAna,
      ev(ana, 9002, '', [
        ['h', group],
        ['name', 'Club Oculto'],
      ]),
    );
    expect(ok[2], isTrue, reason: '$ok');
    expect(await howMany(cAnon, 'anon-abierto'), 1);
    expect(await metadata(cAnon, 'anon-meta-abierto'), 1);
    expect(await count(cAnon), 1);

    // Close it again: it hides from anonymous/non-member once
    // more and the member keeps seeing it.
    ok = await publish(
      cAna,
      ev(ana, 9002, '', [
        ['h', group],
        ['name', 'Club Oculto'],
        ['private'],
        ['hidden'],
      ]),
    );
    expect(ok[2], isTrue, reason: '$ok');
    expect(await howMany(cAnon, 'anon-cerrado'), 0);
    expect(await metadata(cAnon, 'anon-meta-cerrado'), 0);
    expect(await howMany(cBeto, 'beto-cerrado'), 0);
    expect(await howMany(cAna, 'ana-cerrado'), 1);
  });

  // The temp table updates by difference when alternating sets
  // (banco/bench_grupos_alternados.py): each set must hide
  // exactly its own groups, also when passing through empty
  // and when more than half changes (full reload).
  test('SQL gate alternating hidden sets by difference', () async {
    final dir = await Directory.systemTemp.createTemp('groups_alt');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    String hex(int n) => n.toRadixString(16).padLeft(64, '0');
    for (var i = 0; i < 6; i++) {
      expect(
        store.save(
          Event(
            id: hex(100 + i),
            pubkey: hex(1),
            createdAt: 1700000000 + i,
            kind: 9,
            tags: [
              ['h', 'g$i'],
            ],
            content: 'chat $i',
            sig: hex(2) + hex(3),
          ),
        ),
        isTrue,
      );
      expect(
        store.save(
          Event(
            id: hex(200 + i),
            pubkey: hex(1),
            createdAt: 1700000000 + i,
            kind: 39000,
            tags: [
              ['d', 'g$i'],
            ],
            content: '',
            sig: hex(2) + hex(3),
          ),
        ),
        isTrue,
      );
    }
    final all = {for (var i = 0; i < 6; i++) 'g$i'};
    int visible(Set<String> messages, Set<String> metadata) => store.count(
      [
        Filter({
          'kinds': [9, 39000],
        }),
      ],
      hideGroups: messages,
      hideGroupMetadata: metadata,
    );
    // Anonymous hides everything; a g0 member hides the rest;
    // alternating does not mix, and repeating a set neither.
    for (var lap = 0; lap < 2; lap++) {
      expect(visible(all, all), 0);
      expect(visible(all.difference({'g0'}), all.difference({'g0'})), 2);
      expect(visible(all, all), 0);
    }
    // Messages only / metadata only, and empty sets.
    expect(visible(all, const {}), 6);
    expect(visible(const {}, all), 6);
    expect(visible(const {}, const {}), 12);
    // Large change (full reload) and back to a small difference.
    expect(visible({'g5'}, {'g5'}), 10);
    expect(visible(all, all), 0);
    expect(visible(all.difference({'g5'}), all.difference({'g5'})), 2);
  });
}
