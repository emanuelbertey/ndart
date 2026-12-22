/// One-shot startup VACUUM (`[database] vacuum = true`).
///
/// Deleting data (for example clearing the pre-serialized
/// `raw` column) frees pages inside the SQLite file but
/// does not shrink the file; VACUUM rebuilds it without
/// the free pages. It is a maintenance operation, so it
/// runs only when asked, once: after a successful VACUUM
/// the flag is rewritten to false in the relay.toml it
/// came from, so the next start is normal. A failed
/// VACUUM leaves the flag true for a retry; a TOML that
/// cannot be rewritten only warns, the relay keeps
/// serving either way.
library;

import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'relay_config.dart';

/// Runs the one-shot VACUUM when [config] asks for it.
/// [db] must already be open and migrated; [dbPath] is
/// only used to report the file size before and after.
/// [log] receives the console lines (stdout by default).
void runStartupVacuum(
  Database db,
  RelayConfig config,
  String dbPath, {
  void Function(String)? log,
}) {
  if (!config.databaseVacuum) return;
  final say = log ?? print;
  final before = _fileSize(dbPath);
  try {
    db.execute('VACUUM');
    // In WAL mode the rebuilt pages land in the -wal file
    // first; truncate it so the size report is real.
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  } catch (e) {
    say(
      'warning: VACUUM failed ($e); [database] vacuum stays '
      'true so the next start retries it',
    );
    return;
  }
  final after = _fileSize(dbPath);
  say('vacuum: database rebuilt, $before -> $after bytes');
  final toml = config.sourcePath;
  if (toml == null) {
    say(
      'warning: vacuum done but no relay.toml to update; '
      'set [database] vacuum = false by hand or it runs '
      'again on the next start',
    );
    return;
  }
  try {
    if (rewriteVacuumFlag(toml)) {
      say('vacuum: [database] vacuum set back to false in $toml');
    } else {
      say(
        'warning: vacuum done but no vacuum = true line found '
        'in $toml; set [database] vacuum = false by hand '
        'or it runs again on the next start',
      );
    }
  } catch (e) {
    say(
      'warning: vacuum done but $toml could not be rewritten '
      '($e); set [database] vacuum = false by hand or it '
      'runs again on the next start',
    );
  }
}

int _fileSize(String path) {
  try {
    return File(path).lengthSync();
  } catch (_) {
    return -1;
  }
}

/// Flips `vacuum = true` (or the Spanish alias `vaciar`)
/// to false inside the `[database]` / `[base_de_datos]`
/// section of the TOML at [path], preserving every other
/// line, comment and spacing as written. Returns false
/// when no such line exists; throws when the file cannot
/// be read or written.
bool rewriteVacuumFlag(String path) {
  final file = File(path);
  final lines = file.readAsStringSync().split('\n');
  var inDatabase = false;
  var changed = false;
  final section = RegExp(r'^\s*\[([^\]]+)\]\s*(#.*)?$');
  final key = RegExp(r'^(\s*(?:vacuum|vaciar)\s*=\s*)true(\s*(?:#.*)?)$');
  for (var i = 0; i < lines.length; i++) {
    final header = section.firstMatch(lines[i]);
    if (header != null) {
      final name = header.group(1)!.trim();
      inDatabase = name == 'database' || name == 'base_de_datos';
      continue;
    }
    if (!inDatabase) continue;
    final match = key.firstMatch(lines[i]);
    if (match != null) {
      lines[i] = '${match.group(1)}false${match.group(2)}';
      changed = true;
    }
  }
  if (!changed) return false;
  file.writeAsStringSync(lines.join('\n'));
  return true;
}
