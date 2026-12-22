/// Interactive console of a running relay: the operator
/// types commands on stdin (`help`, `clear`, `ip_list`,
/// `nip_list`, `stats`, `npub_stats`, `ban_list`, `ban`,
/// `unban`) and
/// reads the in-memory session statistics and the NIP-86
/// ban list. Session data lives only in memory; bans go
/// to the same SQLite management lists the relay checks
/// on every event, so a console ban applies at once.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'nip19.dart';
import 'relay_config.dart';
import 'session.dart';
import 'session_stats.dart';

/// Console help text, printed by `help`.
const consoleHelp = '''
Console commands (this session, in memory):
  help              show this help
  clear             clear the console screen
  ip_list           IPs seen this session: connections now,
                    times connected, first/last seen
  nip_list          event kinds seen this session, with
                    their NIP and count, most first
  stats [n]         session summary plus the last n
                    30-minute records (default 1);
                    stats 2 = the two newest records
  npub_stats [n]    most active authors this session
                    (default 20), numbered from 1
  ban_list          banned pubkeys, numbered from 1
  ban <id|npub> [reason...]
                    ban by npub_stats id or by npub/hex
  unban <id|npub>   unban by ban_list id or by npub/hex
  list              same as ban_list
''';

/// The interactive console over one relay [Session].
///
/// The numeric ids are the ones shown by the last
/// `npub_stats` (for `ban`) and the last `ban_list` (for
/// `unban`) printed in this console; running the list
/// again renumbers. Without a previous list, the current
/// order is used.
class RelayConsole {
  /// Creates a console over [session]; output lines go to
  /// [out] (stdout by default).
  RelayConsole(this.session, {void Function(String)? out})
    : _out = out ?? ((line) => stdout.writeln(line));

  /// The running relay session this console inspects.
  final Session session;
  final void Function(String) _out;

  List<String> _npubIds = const [];
  List<String> _banIds = const [];

  /// Handles one typed line. Unknown commands print a
  /// short error pointing at `help`; nothing throws.
  void handleLine(String line) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) return;
    final command = parts.first;
    final args = parts.sublist(1);
    switch (command) {
      case 'help':
        _out(consoleHelp);
      case 'clear':
        // ANSI clear screen + cursor home; Windows
        // Terminal and modern conhost handle VT escapes.
        _out('\x1B[2J\x1B[H');
      case 'ip_list':
        _ipList();
      case 'nip_list':
        _nipList();
      case 'stats':
        _stats(args);
      case 'npub_stats':
        _npubStats(args);
      case 'ban_list' || 'list':
        _banList();
      case 'ban':
        _ban(args);
      case 'unban':
        _unban(args);
      default:
        _out('unknown command: $command (type help)');
    }
  }

  String _time(DateTime? t) => t == null
      ? '-'
      : '${t.hour.toString().padLeft(2, '0')}:'
            '${t.minute.toString().padLeft(2, '0')}:'
            '${t.second.toString().padLeft(2, '0')}';

  void _ipList() {
    final stats = session.stats;
    final live = <String, int>{};
    for (final ip in session.ips.values) {
      live[ip] = (live[ip] ?? 0) + 1;
    }
    final entries = stats.ips.entries.toList()
      ..sort(
        (a, b) => (b.value.lastSeen ?? stats.startedAt).compareTo(
          a.value.lastSeen ?? stats.startedAt,
        ),
      );
    _out(
      'IPs seen this session (${entries.length}, '
      '${live.length} connected now):',
    );
    for (final e in entries) {
      _out(
        '  ${e.key}  now: ${live[e.key] ?? 0}  '
        'connected: ${e.value.connections}x  '
        'first: ${_time(e.value.firstSeen)}  '
        'last: ${_time(e.value.lastSeen)}',
      );
    }
  }

  void _nipList() {
    final kinds = session.stats.topKinds();
    _out(
      'kinds seen this session (${session.stats.eventsSeen} '
      'events):',
    );
    for (final (kind, count) in kinds) {
      _out('  kind $kind  ${nipForKind(kind) ?? '-'}  $count');
    }
  }

  void _stats(List<String> args) {
    final n = args.isEmpty ? 1 : int.tryParse(args.first);
    if (n == null || n < 0) {
      _out('usage: stats [n]');
      return;
    }
    final stats = session.stats;
    final uptime = DateTime.now().difference(stats.startedAt);
    _out(
      'session since ${_time(stats.startedAt)} '
      '(up ${uptime.inHours}h ${uptime.inMinutes % 60}m): '
      '${stats.eventsSeen} events seen, '
      '${stats.ips.length} IPs seen, '
      '${session.clients.length} connections now, '
      '${session.distinctConnectedIps} distinct IPs now',
    );
    final records = stats.records;
    if (records.isEmpty) {
      _out('no 30-minute records yet this session');
      return;
    }
    final shown = records.skip(records.length - n.clamp(0, records.length));
    for (final r in shown) {
      _out(
        '  ${_time(r.at)}  events ${r.totalEvents} '
        '(+${r.addedEvents} new), '
        'distinct IPs: ${r.distinctIps}, '
        'connections: ${r.connections}',
      );
    }
  }

  void _npubStats(List<String> args) {
    final n = args.isEmpty ? 20 : int.tryParse(args.first);
    if (n == null || n < 1) {
      _out('usage: npub_stats [n]');
      return;
    }
    final top = session.stats.topPubkeys(n);
    _npubIds = [for (final (hex, _) in top) hex];
    _out('most active authors this session (ban <id>):');
    for (var i = 0; i < top.length; i++) {
      final (hex, count) = top[i];
      final banned = session.management.has('banpubkey', hex);
      _out(
        '  ${i + 1}  ${encodeNpub(hex)}  $count events'
        '${banned ? '  [banned]' : ''}',
      );
    }
  }

  void _banList() {
    final entries = session.management.listEntries('banpubkey', 'pubkey');
    _banIds = [for (final e in entries) e['pubkey']!];
    _out('banned pubkeys (${entries.length}, unban <id>):');
    for (var i = 0; i < entries.length; i++) {
      final hex = entries[i]['pubkey']!;
      final reason = entries[i]['reason']!;
      _out(
        '  ${i + 1}  ${encodeNpub(hex)}  $hex'
        '${reason.isEmpty ? '' : '  ($reason)'}',
      );
    }
  }

  /// Resolves a ban/unban target: a number is an id from
  /// [ids] (the last list shown), anything else must be
  /// an npub or 64-char hex.
  String? _resolve(String target, List<String> ids, String listCommand) {
    final id = int.tryParse(target);
    if (id != null) {
      if (id < 1 || id > ids.length) {
        _out(
          'no id $id: run $listCommand first '
          '(${ids.length} entries)',
        );
        return null;
      }
      return ids[id - 1];
    }
    final hex = normalizeModerationId(target, 'npub');
    if (hex == null) {
      _out(
        'invalid pubkey "$target": expected an id, '
        'an npub or 64-char hex',
      );
    }
    return hex;
  }

  void _ban(List<String> args) {
    if (args.isEmpty) {
      _out('usage: ban <id|npub> [reason...]');
      return;
    }
    if (_npubIds.isEmpty) {
      _npubIds = [for (final (hex, _) in session.stats.topPubkeys(20)) hex];
    }
    final hex = _resolve(args.first, _npubIds, 'npub_stats');
    if (hex == null) return;
    final reason = args.length > 1 ? args.sublist(1).join(' ') : 'console';
    session.management.addToList('banpubkey', hex, reason);
    _out('banned ${encodeNpub(hex)} ($hex)');
  }

  void _unban(List<String> args) {
    if (args.isEmpty) {
      _out('usage: unban <id|npub>');
      return;
    }
    if (_banIds.isEmpty) {
      _banIds = session.management.keys('banpubkey');
    }
    final hex = _resolve(args.first, _banIds, 'ban_list');
    if (hex == null) return;
    final wasBanned = session.management.has('banpubkey', hex);
    session.management.removeFromList('banpubkey', hex);
    _out(
      wasBanned
          ? 'unbanned ${encodeNpub(hex)} ($hex)'
          : 'not banned: ${encodeNpub(hex)} ($hex)',
    );
  }
}

/// Attaches the interactive console to [input] lines
/// (stdin by default) for the running relay [session].
/// Returns the subscription so the caller can cancel it
/// on shutdown. Only attach when stdin is a terminal:
/// piped input is not an operator.
StreamSubscription<String> attachRelayConsole(
  Session session, {
  Stream<List<int>>? input,
  void Function(String)? out,
}) {
  final console = RelayConsole(session, out: out);
  return (input ?? stdin)
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(console.handleLine, onError: (_) {});
}
