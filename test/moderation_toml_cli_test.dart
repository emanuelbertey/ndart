/// [moderation] in relay.toml (banned pubkeys/events/kinds
/// seeded into the NIP-86 lists at startup) and the CLI
/// moderation commands (ban/unban/list/help) over the same
/// SQLite database.
library;

import 'dart:io';

import 'package:ndart/cli.dart';
import 'package:ndart/management.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/session.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

const _hexA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _hexB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _hexC =
    'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';

void main() {
  group('[moderation] relay.toml', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('mod'));
    tearDown(() => dir.delete(recursive: true));

    Future<(RelayConfig, List<String>)> load(String toml) async {
      final f = File('${dir.path}/relay.toml');
      await f.writeAsString(toml);
      return RelayConfig.load(path: f.path, environment: {});
    }

    test('npub and hex entries normalize to hex; kinds parse', () async {
      final (c, notices) = await load('''
[moderation]
banned_pubkeys = ["${encodeNpub(_hexA)}", "${_hexB.toUpperCase()}"]
banned_events = ["${encodeNote(_hexB)}"]
disallowed_kinds = [1, 7]
''');
      expect(notices, isEmpty);
      expect(c.bannedPubkeys, {_hexA, _hexB});
      expect(c.bannedEvents, {_hexB});
      expect(c.disallowedKinds, {1, 7});
    });

    test('spanish section and keys are aliases', () async {
      final (c, notices) = await load('''
[moderacion]
baneados = ["$_hexA"]
eventos_baneados = ["$_hexB"]
kinds_no_permitidos = [42]
''');
      expect(notices, isEmpty);
      expect(c.bannedPubkeys, {_hexA});
      expect(c.bannedEvents, {_hexB});
      expect(c.disallowedKinds, {42});
    });

    test('invalid entries warn and are ignored, never crash', () async {
      final (c, notices) = await load('''
[moderation]
banned_pubkeys = ["npub1invalid", "xyz", "$_hexA", "${encodeNote(_hexB)}"]
disallowed_kinds = [-1, "nope", 7]
''');
      expect(c.bannedPubkeys, {_hexA});
      expect(c.disallowedKinds, {7});
      expect(notices.length, 5);
      expect(notices.every((a) => a.contains('[moderation]')), isTrue);
    });

    test('banlist txt: npub, hex, comments, blanks, union, dupes', () async {
      await File('${dir.path}/banlist.txt').writeAsString('''
# spammers
${encodeNpub(_hexA)}

${_hexB.toUpperCase()}   # trailing comment
$_hexA
   # indented comment
''');
      // Relative path: resolved next to relay.toml (the temp
      // dir), not the process working directory.
      final (c, notices) = await load('''
[moderation]
banned_pubkeys = ["$_hexC", "$_hexA"]
banlist = "banlist.txt"
''');
      expect(notices, isEmpty);
      expect(c.bannedPubkeys, {_hexA, _hexB, _hexC});
    });

    test('[policy] banlist spelling and spanish key alias', () async {
      await File(
        '${dir.path}/baneados.txt',
      ).writeAsString('${encodeNpub(_hexA)}\n$_hexB\n');
      var (c, notices) = await load('''
[policy]
banlist = "baneados.txt"
''');
      expect(notices, isEmpty);
      expect(c.bannedPubkeys, {_hexA, _hexB});

      (c, notices) = await load('''
[moderacion]
lista_baneados = "baneados.txt"
''');
      expect(notices, isEmpty);
      expect(c.bannedPubkeys, {_hexA, _hexB});
    });

    test('banlist invalid lines warn with line number, valid kept', () async {
      await File('${dir.path}/banlist.txt').writeAsString('''
$_hexA
npub1invalid
${encodeNote(_hexB)} # a note is not a pubkey
xyz
''');
      final (c, notices) = await load('''
[moderation]
banlist = "banlist.txt"
''');
      expect(c.bannedPubkeys, {_hexA});
      expect(notices.length, 3);
      expect(notices[0], contains('line 2'));
      expect(notices[1], contains('line 3'));
      expect(notices[2], contains('line 4'));
      expect(notices.every((a) => a.contains('banlist.txt')), isTrue);
    });

    test('missing banlist file warns, relay config still loads', () async {
      final (c, notices) = await load('''
[moderation]
banned_pubkeys = ["$_hexA"]
banlist = "no-such-file.txt"
''');
      expect(c.bannedPubkeys, {_hexA});
      expect(notices.length, 1);
      expect(notices.single, contains('no-such-file.txt'));
    });

    test('banlist with wrong type warns and is ignored', () async {
      final (c, notices) = await load('''
[moderation]
banlist = 42
''');
      expect(c.bannedPubkeys, isEmpty);
      expect(notices.length, 1);
      expect(notices.single, contains('[moderation] banlist'));
    });

    test('startup seeds management once, restart no duplicate', () async {
      final config = RelayConfig(
        bannedPubkeys: {_hexA},
        bannedEvents: {_hexB},
        disallowedKinds: {7},
      );
      final dbPath = '${dir.path}/relay.db';
      for (var start = 0; start < 2; start++) {
        final store = SqliteStore.open(dbPath, config);
        final session = Session(store, config: config);
        expect(session.management.has('banpubkey', _hexA), isTrue);
        expect(session.management.has('banevent', _hexB), isTrue);
        expect(session.management.has('disallowkind', '7'), isTrue);
        expect(session.management.keys('banpubkey'), [_hexA]);
        store.close();
      }
    });
  });

  group('CLI ban/unban/list/help', () {
    late Directory dir;
    late String dbPath;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cli');
      dbPath = '${dir.path}/relay.db';
    });
    tearDown(() => dir.delete(recursive: true));

    (int, String) cli(List<String> args) {
      final lines = <String>[];
      final code = runCli(args, out: lines.add, err: lines.add);
      return (code, lines.join('\n'));
    }

    test('help prints usage and exits 0', () {
      for (final arg in ['help', '--help', '-h']) {
        final (code, output) = cli([arg]);
        expect(code, 0);
        expect(output, contains('ndart ban'));
        expect(output, contains('ndart list'));
      }
    });

    test('ban by npub, list shows it, unban removes it', () {
      final npub = encodeNpub(_hexA);
      var (code, output) = cli(['ban', npub, dbPath, 'spam', 'bot']);
      expect(code, 0);
      expect(output, contains('banned $npub'));

      (code, output) = cli(['list', dbPath]);
      expect(code, 0);
      expect(output, contains('banned pubkeys (1)'));
      expect(output, contains(npub));
      expect(output, contains('(spam bot)'));

      // Same database the relay reads: management sees it.
      final store = SqliteStore.open(dbPath);
      expect(
        Management(store.db, store.prepared).has('banpubkey', _hexA),
        isTrue,
      );
      store.close();

      (code, output) = cli(['unban', _hexA, dbPath]);
      expect(code, 0);
      expect(output, contains('unbanned $npub'));

      (code, output) = cli(['list', dbPath]);
      expect(output, contains('banned pubkeys (0)'));

      (code, output) = cli(['unban', npub, dbPath]);
      expect(code, 0);
      expect(output, contains('not banned'));
    });

    test('invalid pubkey and unknown command fail with usage', () {
      expect(cli(['ban', 'xyz', dbPath]).$1, 1);
      expect(cli(['ban']).$1, 1);
      final (code, output) = cli(['frobnicate']);
      expect(code, 1);
      expect(output, contains('unknown command'));
    });
  });
}
