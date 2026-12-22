/// Interactive console commands over a live session:
/// ip_list, nip_list, stats, npub_stats, ban_list and
/// ban/unban by numeric id or npub.
library;

import 'dart:io';

import 'package:ndart/console.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/session.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

const _hexA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _hexB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  late Directory dir;
  late SqliteStore store;
  late Session session;
  late List<String> lines;
  late RelayConsole console;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('console');
    store = SqliteStore.open('${dir.path}/relay.db');
    session = Session(store);
    lines = [];
    console = RelayConsole(session, out: lines.add);
    // Session activity: two IPs, author A busier than B.
    session.stats.noteConnect('203.0.113.7');
    session.stats.noteConnect('203.0.113.7');
    session.stats.noteConnect('198.51.100.9');
    for (var i = 0; i < 5; i++) {
      session.stats.noteEvent(_hexA, 1);
    }
    session.stats.noteEvent(_hexB, 7);
    session.stats.noteEvent(_hexB, 7);
    session.stats.record(
      totalEvents: 100,
      distinctIps: 2,
      connections: 3,
      baselineTotal: 90,
    );
    session.stats.record(totalEvents: 130, distinctIps: 1, connections: 2);
  });
  tearDown(() async {
    store.close();
    await dir.delete(recursive: true);
  });

  String run(String line) {
    lines.clear();
    console.handleLine(line);
    return lines.join('\n');
  }

  test('help lists every command', () {
    final out = run('help');
    for (final command in [
      'clear',
      'ip_list',
      'nip_list',
      'stats',
      'npub_stats',
      'ban_list',
      'ban',
      'unban',
    ]) {
      expect(out, contains(command));
    }
  });

  test('clear emits the ANSI clear-screen escape', () {
    expect(run('clear'), '\x1B[2J\x1B[H');
    expect(run('cls'), contains('unknown command'));
  });

  test('ip_list shows session IPs and connection counts', () {
    final out = run('ip_list');
    expect(out, contains('203.0.113.7'));
    expect(out, contains('connected: 2x'));
    expect(out, contains('198.51.100.9'));
  });

  test('nip_list shows kinds with NIP and count', () {
    final out = run('nip_list');
    expect(out, contains('kind 1  NIP-01  5'));
    expect(out, contains('kind 7  NIP-25  2'));
  });

  test('stats shows last record, stats 2 the two newest', () {
    var out = run('stats');
    expect(out, contains('events 130 (+30 new)'));
    expect(out, isNot(contains('events 100')));
    out = run('stats 2');
    expect(out, contains('events 100 (+10 new)'));
    expect(out, contains('events 130 (+30 new)'));
  });

  test('npub_stats numbers authors, ban <id> bans that author', () {
    var out = run('npub_stats');
    expect(out, contains('1  ${encodeNpub(_hexA)}  5 events'));
    expect(out, contains('2  ${encodeNpub(_hexB)}  2 events'));

    out = run('ban 1 spam');
    expect(out, contains('banned ${encodeNpub(_hexA)}'));
    expect(session.management.has('banpubkey', _hexA), isTrue);
    expect(
      session.management.listEntries('banpubkey', 'pubkey').single,
      containsPair('reason', 'spam'),
    );

    out = run('npub_stats');
    expect(out, contains('[banned]'));
  });

  test('ban_list numbers banned, unban <id> uses that list', () {
    run('ban ${encodeNpub(_hexB)}');
    run('ban $_hexA');
    var out = run('ban_list');
    expect(out, contains('banned pubkeys (2'));
    // ban_list order is by pubkey: A is id 1, B is id 2,
    // the opposite of npub_stats order.
    expect(out, contains('1  ${encodeNpub(_hexA)}'));
    expect(out, contains('2  ${encodeNpub(_hexB)}'));

    out = run('unban 2');
    expect(out, contains('unbanned ${encodeNpub(_hexB)}'));
    expect(session.management.has('banpubkey', _hexB), isFalse);
    expect(session.management.has('banpubkey', _hexA), isTrue);

    out = run('unban ${encodeNpub(_hexA)}');
    expect(out, contains('unbanned'));
    expect(run('ban_list'), contains('banned pubkeys (0'));
  });

  test('bad ids and unknown commands do not throw', () {
    expect(run('ban 99'), contains('no id 99'));
    expect(run('unban 99'), contains('no id 99'));
    expect(run('ban xyz'), contains('invalid pubkey'));
    expect(run('frobnicate'), contains('unknown command'));
    expect(run(''), isEmpty);
  });
}
