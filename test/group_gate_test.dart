/// NIP-29 broadcast gate (`groupGate`, resolved once
/// per event instead of per connected client,
/// banco/bench_porton_grupo.dart): the per-authenticated test
/// must give the same as the usual rule — private
/// members only, 9000/9001 recipient receives its join/leave,
/// hidden metadata members only, open or nonexistent group
/// for everyone.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip29_group.dart';
import 'package:ndart/session.dart';
import 'package:test/test.dart';

String hex(String seed) => seed.codeUnits
    .fold(0, (a, c) => a * 31 + c)
    .toRadixString(16)
    .padLeft(64, '0');

void main() {
  test('groupGate: private, 9000 recipient, hidden and open', () async {
    final dir = await Directory.systemTemp.createTemp('group_gate');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final session = Session(store, verificationWorkers: 0);

    Event ev(String id, int kind, List<List<String>> tags) => Event(
          id: hex(id),
          pubkey: hex('admin'),
          createdAt: 1700000000,
          kind: kind,
          tags: tags,
          content: '',
          sig: hex('sig-$id') + hex('sig2-$id'),
        );

    // Private hidden group created by admin (member).
    store.save(ev('crea', 9007, [
      ['h', 'club'],
      ['private'],
      ['hidden'],
    ]));
    final admin = {hex('admin')};
    final third = {hex('tercero')};
    const anonymous = <String>{};

    final message = ev('msg', 9, [
      ['h', 'club'],
    ]);
    final gate = groupGate(session, message);
    expect(gate(admin), isTrue);
    expect(gate(third), isFalse);
    expect(gate(anonymous), isFalse);
    expect(canReadGroup(session, message, admin), isTrue);

    // Join 9000: the recipient receives it even if not a member.
    final join = ev('alta', 9000, [
      ['h', 'club'],
      ['p', hex('tercero')],
    ]);
    expect(groupGate(session, join)(third), isTrue);
    expect(groupGate(session, join)(anonymous), isFalse);

    // Hidden group 39000 metadata: members only.
    final metadata = ev('meta', 39000, [
      ['d', 'club'],
    ]);
    expect(groupGate(session, metadata)(admin), isTrue);
    expect(groupGate(session, metadata)(third), isFalse);

    // Without h, with nonexistent h and metadata without d: for everyone.
    for (final e in [
      ev('sin-h', 1, [
        ['t', 'tema'],
      ]),
      ev('h-falso', 1, [
        ['h', 'no-existe'],
      ]),
      ev('meta-sin-d', 39000, []),
    ]) {
      expect(groupGate(session, e)(anonymous), isTrue, reason: e.id);
    }
  });
}
