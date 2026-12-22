/// Command-line moderation for the ndart binary: `ban`,
/// `unban`, `list` and `help`, operating directly on the
/// relay SQLite database (the same NIP-86 management lists
/// the relay checks on every event). The relay itself
/// starts as always when no command is given; a command
/// runs, prints its result and exits without listening.
///
/// Note: a running relay keeps the ban lists cached in
/// memory, so a CLI change applies from the next relay
/// restart. Entries seeded from relay.toml `[moderation]`
/// are re-added at startup while they stay in the file.
library;

import 'dart:io';

import 'management.dart';
import 'nip19.dart';
import 'relay_config.dart';
import 'sqlite_store.dart';

/// The commands the binary understands instead of starting
/// the relay.
const cliCommands = {'ban', 'unban', 'list', 'help', '--help', '-h'};

/// Usage text printed by `help` / `--help` and on errors.
const cliUsage = '''
ndart - Nostr relay in Dart + SQLite

Start the relay:
  ndart [port] [sqlite_path] [identity_path]
      Defaults: port 7777, relay.db, relay_identidad.key.
      Everything adjustable lives in relay.toml.

Moderation commands (same SQLite database, no listening):
  ndart ban <npub|hex> [sqlite_path] [reason...]
      Ban a pubkey: its events are rejected (NIP-86).
  ndart unban <npub|hex> [sqlite_path]
      Remove a pubkey from the ban list.
  ndart list [sqlite_path]
      List banned pubkeys, banned events and disallowed
      kinds, with their reasons.
  ndart help
      Show this help.

sqlite_path defaults to relay.db. A running relay caches
the lists in memory: CLI changes apply from its next
restart. Pubkeys banned in relay.toml [moderation] are
re-added at startup while they stay in the file.

While the relay runs, its console (type help there) has
the live session commands: ip_list, nip_list, stats [n],
npub_stats, ban_list, ban <id|npub>, unban <id|npub>.
''';

/// Runs one moderation command and returns the process
/// exit code (0 ok, 1 usage or database error). [out] and
/// [err] default to stdout/stderr; tests capture them.
int runCli(
  List<String> args, {
  void Function(String)? out,
  void Function(String)? err,
}) {
  final void Function(String) printOut =
      out ?? ((line) => stdout.writeln(line));
  final void Function(String) printErr =
      err ?? ((line) => stderr.writeln(line));
  if (args.isEmpty) {
    printErr(cliUsage);
    return 1;
  }
  final command = args.first;
  if (command == 'help' || command == '--help' || command == '-h') {
    printOut(cliUsage);
    return 0;
  }
  if (command != 'ban' && command != 'unban' && command != 'list') {
    printErr('unknown command: $command\n$cliUsage');
    return 1;
  }
  final rest = args.sublist(1);
  String? pubkeyHex;
  var dbPath = 'relay.db';
  var reason = 'cli';
  if (command == 'list') {
    if (rest.length > 1) {
      printErr('usage: ndart list [sqlite_path]');
      return 1;
    }
    if (rest.isNotEmpty) dbPath = rest.first;
  } else {
    if (rest.isEmpty) {
      printErr(
        'usage: ndart $command <npub|hex> [sqlite_path] '
        '${command == 'ban' ? '[reason...]' : ''}',
      );
      return 1;
    }
    pubkeyHex = normalizeModerationId(rest.first, 'npub');
    if (pubkeyHex == null) {
      printErr(
        'invalid pubkey "${rest.first}": '
        'expected an npub or 64-char hex',
      );
      return 1;
    }
    if (rest.length > 1) dbPath = rest[1];
    if (command == 'ban' && rest.length > 2) {
      reason = rest.sublist(2).join(' ');
    }
  }
  SqliteStore? store;
  try {
    store = SqliteStore.open(dbPath);
    final management = Management(store.db, store.prepared);
    switch (command) {
      case 'ban':
        management.addToList('banpubkey', pubkeyHex!, reason);
        printOut('banned ${encodeNpub(pubkeyHex)} ($pubkeyHex)');
      case 'unban':
        final wasBanned = management.has('banpubkey', pubkeyHex!);
        management.removeFromList('banpubkey', pubkeyHex);
        printOut(
          wasBanned
              ? 'unbanned ${encodeNpub(pubkeyHex)} ($pubkeyHex)'
              : 'not banned: ${encodeNpub(pubkeyHex)} ($pubkeyHex)',
        );
      case 'list':
        _printList(management, printOut);
    }
    return 0;
  } catch (e) {
    printErr('error: could not open $dbPath ($e)');
    return 1;
  } finally {
    store?.close();
  }
}

void _printList(Management management, void Function(String) printOut) {
  final pubkeys = management.listEntries('banpubkey', 'pubkey');
  printOut('banned pubkeys (${pubkeys.length}):');
  for (final entry in pubkeys) {
    final hex = entry['pubkey']!;
    final reason = entry['reason']!;
    printOut(
      '  ${encodeNpub(hex)}  $hex'
      '${reason.isEmpty ? '' : '  ($reason)'}',
    );
  }
  final events = management.listEntries('banevent', 'id');
  printOut('banned events (${events.length}):');
  for (final entry in events) {
    final reason = entry['reason']!;
    printOut('  ${entry['id']}${reason.isEmpty ? '' : '  ($reason)'}');
  }
  final kinds = management.keys('disallowkind');
  printOut(
    'disallowed kinds (${kinds.length}):'
    '${kinds.isEmpty ? '' : ' ${kinds.join(', ')}'}',
  );
}
