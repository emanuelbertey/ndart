/// The banlist text file declared from relay.toml
/// (`banlist = "banlist.txt"` under `[moderation]`, or
/// `[policy]`): one banned pubkey per line, npub or
/// 64-char hex, `#` comments (whole line or trailing) and
/// blank lines ignored. Read once at startup, like the
/// rest of relay.toml: no hot-reload, restart to re-read.
/// Entries join the inline `banned_pubkeys` list and are
/// seeded into the NIP-86 banpubkey list; removing a line
/// later does NOT unban by itself (the entry persists in
/// SQLite, unban from the console or CLI).
library;

import 'dart:io';

import 'nip19.dart';

/// Normalizes a moderation entry to lowercase 64-char hex:
/// accepts hex as-is, or a bech32 entity of [bech32Type]
/// (`npub` for pubkeys, `note` for event ids). Returns null
/// for anything else (wrong prefix, bad checksum, garbage),
/// so callers can warn and skip it instead of crashing.
String? normalizeModerationId(String raw, String bech32Type) {
  final text = raw.trim();
  if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(text)) {
    return text.toLowerCase();
  }
  try {
    final decoded = decodeNip19(text);
    return decoded.type == bech32Type ? decoded.special : null;
  } on FormatException {
    return null;
  }
}

/// Reads the banlist file at [path] and returns the banned
/// pubkeys as lowercase hex, duplicates removed. A missing
/// or unreadable file and invalid lines append a warning
/// to [warnings] (with file and line number) and are
/// ignored: the relay always starts.
Set<String> loadBanlistFile(String path, List<String> warnings) {
  final String content;
  try {
    content = File(path).readAsStringSync();
  } on FileSystemException catch (e) {
    warnings.add(
      'banlist file $path could not be read '
      '(${e.osError?.message ?? e.message}); ignoring it',
    );
    return const {};
  }
  final ids = <String>{};
  final lines = content.split('\n');
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    if (i == 0 && line.startsWith('\uFEFF')) line = line.substring(1);
    final comment = line.indexOf('#');
    if (comment >= 0) line = line.substring(0, comment);
    final entry = line.trim();
    if (entry.isEmpty) continue;
    final hex = normalizeModerationId(entry, 'npub');
    if (hex == null) {
      warnings.add(
        'banlist $path line ${i + 1}: "$entry" is not '
        'a valid npub or 64-char hex; ignoring it',
      );
    } else {
      ids.add(hex);
    }
  }
  return ids;
}
