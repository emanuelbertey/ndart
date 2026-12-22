/// Relay management state in SQLite: bans/allows (NIP-86),
/// members/roles/claims (NIP-43), vanish requests (NIP-62)
/// and editable NIP-11 info. Its own tables, separate from
/// `events`.
///
/// The table and column names (`gestion`, `miembros`,
/// `tipo`, `clave`, `razon`, ...) are the stored schema of
/// existing databases and do not change with the English
/// code names.
library;

import 'package:sqlite3/sqlite3.dart';

import 'sqlite_prepared.dart';
import 'cuckoo_filter.dart';
import 'relay_config.dart';

/// Persistent relay management state stored in SQLite.
///
/// Holds the NIP-86 ban/allow lists, the NIP-43 members,
/// roles and invite claims, the NIP-62 vanish records and
/// the editable NIP-11 relay info. Hot-path lookups (the
/// per-event list and vanish checks, the NIP-11 info) are
/// served from in-memory caches that load lazily from
/// SQLite on first use and stay in sync with every write
/// through this class; SQLite remains the persistent
/// source of truth.
class Management {
  /// Creates the management tables if they do not exist
  /// yet, on the shared relay [Database]. Every query
  /// after that goes through the store's prepared-statement
  /// cache: `db.select`/`db.execute` re-parsed the SQL on
  /// every call. Measured AOT, same binary, alternating
  /// rounds (external bench, in-memory DB, 1,000
  /// members and claims): isMember ~5.2 -> ~3.0 us,
  /// isValidClaim ~4.9 -> ~3.0 us, claimCount ~4.2 -> ~2.6
  /// us, addMember ~4.3 -> ~3.0 us, removeMember ~4.2 ->
  /// ~2.7 us. Same SQL, same rows. isMember, addMember and
  /// the lazy list load still ran unprepared after that
  /// pass; routing them through the cache too measured
  /// (external bench, same setup): isMember hit
  /// ~6.9 -> ~4.3 us, absent ~6.3 -> ~3.8 us, addMember
  /// ~6.0 -> ~4.0 us, 1,000-row list load ~544 -> ~520 us.
  Management(this._db, this._prepared, [RelayConfig? config])
    : _config = config ?? RelayConfig.current {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS gestion (
        tipo TEXT NOT NULL, clave TEXT NOT NULL, razon TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (tipo, clave));
      CREATE TABLE IF NOT EXISTS miembros (
        pubkey TEXT PRIMARY KEY, rol TEXT);
      CREATE TABLE IF NOT EXISTS roles (
        id TEXT PRIMARY KEY, label TEXT, descripcion TEXT,
        color INTEGER, orden INTEGER);
      CREATE TABLE IF NOT EXISTS claims (claim TEXT PRIMARY KEY);
      CREATE TABLE IF NOT EXISTS vanish (
        pubkey TEXT PRIMARY KEY, hasta INTEGER NOT NULL, evento TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS relay_info (
        clave TEXT PRIMARY KEY, valor TEXT NOT NULL);
    ''');
  }
  final Database _db;
  final PreparedStatements _prepared;
  final RelayConfig _config;

  /// Called after a list write (ban/unban and friends) on
  /// the main isolate, so WS worker isolates drop their
  /// copies and reload from SQLite (ws_workers.dart).
  /// Null in the classic single-isolate relay.
  void Function()? onListChange;

  /// Drops every in-memory copy (lists, banned-pubkey
  /// cuckoo, vanish, relay info); the next lookup reloads
  /// from SQLite. A WS worker calls this when the main
  /// isolate announces a management change, so a ban
  /// made through the RPC or the console reaches every
  /// isolate's copy without anyone asking the main
  /// isolate on the hot path.
  void dropCaches() {
    _listCaches.clear();
    _bannedFilter = null;
    _vanishCache = null;
    _infoCache = null;
  }

  // Cuckoo filter of banned pubkeys (cuckoo_filter.dart),
  // built with the banpubkey list cache and kept current
  // on ban/unban. has('banpubkey', ...) runs on every
  // event: no match means definitely not banned and the
  // set lookup is skipped; a match verifies in the set,
  // so a false positive never bans anyone and a banned
  // pubkey never escapes (no false negatives; a saturated
  // filter matches everything and the set decides).
  CuckooFilter? _bannedFilter;

  CuckooFilter _banned() {
    final existing = _bannedFilter;
    if (existing != null) return existing;
    final filter = CuckooFilter(bytesBudget: _config.cuckooBytes);
    for (final pubkey in _list('banpubkey')) {
      filter.add(pubkey);
    }
    return _bannedFilter = filter;
  }

  // In-memory cache of the lists and the vanish records: the
  // EVENT handler checks banpubkey/banevent/disallowkind/
  // allowpubkey and vanishUntil on EVERY event, on the main
  // thread, and each _db.select prepares the statement again
  // (~8 µs): 5 checks = ~42 µs/EVENT measured with
  // an external bench, ~18 % of the total cost of a
  // duplicate (234 µs). The lists only change through the
  // NIP-86 RPC (addToList/removeFromList right here), so the
  // cache loads lazily per type and updates on every write;
  // SQLite remains the persistent source and a relay starting
  // over a seeded database loads it on first use.
  // listEntries()/keys() stay in SQL: they belong to the RPC,
  // not the hot path, and they need the reason.
  final _listCaches = <String, Set<String>>{};
  Map<String, int>? _vanishCache;

  Set<String> _list(String type) => _listCaches.putIfAbsent(
    type,
    () => {
      for (final row in _prepared.selectPrepared(
        'SELECT clave FROM gestion WHERE tipo = ?',
        [type],
      ))
        row['clave'] as String,
    },
  );

  // --- generic NIP-86 lists: type = banpubkey/allowpubkey/... ---
  /// Adds [key] to the NIP-86 list named [type] (for
  /// example `banpubkey`, `allowpubkey`, `banevent`,
  /// `allowkind` or `disallowkind`), with an optional
  /// human-readable [reason]. Adding an existing entry
  /// updates its reason.
  void addToList(String type, String key, [String reason = '']) {
    _prepared.executePrepared(
      'INSERT INTO gestion (tipo, clave, razon) VALUES (?, ?, ?) '
      'ON CONFLICT(tipo, clave) DO UPDATE SET razon = excluded.razon',
      [type, key, reason],
    );
    if (type == 'banpubkey' && (_listCaches[type]?.add(key) ?? false)) {
      _bannedFilter?.add(key);
    } else {
      _listCaches[type]?.add(key);
    }
    onListChange?.call();
  }

  /// Adds [key] to the list named [type] only when absent,
  /// keeping any existing entry (and its reason) untouched.
  /// Used for the relay.toml moderation lists at startup:
  /// restarting never duplicates an entry nor overwrites a
  /// reason set through the NIP-86 RPC.
  void addToListIfAbsent(String type, String key, [String reason = '']) {
    _prepared.executePrepared(
      'INSERT OR IGNORE INTO gestion (tipo, clave, razon) '
      'VALUES (?, ?, ?)',
      [type, key, reason],
    );
    if (type == 'banpubkey' && (_listCaches[type]?.add(key) ?? false)) {
      _bannedFilter?.add(key);
    } else {
      _listCaches[type]?.add(key);
    }
    onListChange?.call();
  }

  /// Removes [key] from the list named [type]; removing
  /// an absent entry is a no-op.
  void removeFromList(String type, String key) {
    _prepared.executePrepared(
      'DELETE FROM gestion WHERE tipo = ? AND clave = ?',
      [type, key],
    );
    if (type == 'banpubkey' && (_listCaches[type]?.remove(key) ?? false)) {
      _bannedFilter?.remove(key);
    } else {
      _listCaches[type]?.remove(key);
    }
    onListChange?.call();
  }

  /// Whether [key] is on the list named [type]. Served
  /// from the in-memory cache: this runs on every event.
  bool has(String type, String key) => type == 'banpubkey'
      ? _banned().mightContain(key) && _list(type).contains(key)
      : _list(type).contains(key);

  /// Every entry of the list named [type], ordered by
  /// key, as maps with [field] holding the key and
  /// `reason` holding its reason — the shape the NIP-86
  /// RPC returns.
  List<Map<String, String>> listEntries(String type, String field) => [
    for (final row in _prepared.selectPrepared(
      'SELECT clave, razon FROM gestion WHERE tipo = ? ORDER BY clave',
      [type],
    ))
      {field: row['clave'] as String, 'reason': row['razon'] as String},
  ];

  /// Just the keys of the list named [type], ordered.
  List<String> keys(String type) => [
    for (final m in listEntries(type, 'clave')) m['clave']!,
  ];

  /// Whether the list named [type] has at least one
  /// entry. Served from the in-memory cache (see above):
  /// this used to be a `LIMIT 1` existence query per
  /// event, which had already cut the OK time from
  /// 164.9 ms to 2.79 ms with the 50,000-entry allowlist
  /// of an external bench, versus loading the
  /// whole list on every EVENT.
  bool hasAny(String type) => _list(type).isNotEmpty;

  // --- NIP-43 members / roles / claims ---
  /// Whether [pubkey] is a NIP-43 relay member.
  bool isMember(String pubkey) => _prepared.selectPrepared(
    'SELECT 1 FROM miembros WHERE pubkey = ?',
    [pubkey],
  ).isNotEmpty;

  /// Adds [pubkey] as a member; adding an existing
  /// member is a no-op and keeps its role.
  void addMember(String pubkey) => _prepared.executePrepared(
    'INSERT OR IGNORE INTO miembros (pubkey) VALUES (?)',
    [pubkey],
  );

  /// Removes [pubkey] from the members.
  void removeMember(String pubkey) => _prepared.executePrepared(
    'DELETE FROM miembros WHERE pubkey = ?',
    [pubkey],
  );

  /// All members ordered by pubkey, each as a
  /// (pubkey, role id) record; the role is null when the
  /// member has none assigned.
  List<(String, String?)> members() => [
    for (final row in _prepared.selectPrepared(
      'SELECT pubkey, rol FROM miembros ORDER BY pubkey',
      const [],
    ))
      (row['pubkey'] as String, row['rol'] as String?),
  ];

  /// Creates or updates the NIP-43 role [id] with its
  /// [label], [description], [color] and [order]
  /// (display order); any of them may be null.
  void saveRole(
    String id,
    String? label,
    String? description,
    int? color,
    int? order,
  ) => _prepared.executePrepared(
    'INSERT INTO roles VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) '
    'DO UPDATE SET label=excluded.label, descripcion=excluded.descripcion, '
    'color=excluded.color, orden=excluded.orden',
    [id, label, description, color, order],
  );

  /// Deletes the role [id] and clears it from every
  /// member that had it assigned.
  void deleteRole(String id) {
    _prepared.executePrepared('DELETE FROM roles WHERE id = ?', [id]);
    _prepared.executePrepared('UPDATE miembros SET rol = NULL WHERE rol = ?', [
      id,
    ]);
  }

  /// Whether a role with id [id] exists.
  bool roleExists(String id) => _prepared.selectPrepared(
    'SELECT 1 FROM roles WHERE id = ?',
    [id],
  ).isNotEmpty;

  /// Assigns role [role] to [pubkey], adding it as a
  /// member first if needed; a null [role] clears the
  /// member's role.
  void assignRole(String pubkey, String? role) {
    addMember(pubkey);
    _prepared.executePrepared('UPDATE miembros SET rol = ? WHERE pubkey = ?', [
      role,
      pubkey,
    ]);
  }

  /// All pending NIP-43 invite claims, ordered.
  List<String> claims() => [
    for (final row in _prepared.selectPrepared(
      'SELECT claim FROM claims ORDER BY claim',
      const [],
    ))
      row['claim'] as String,
  ];

  /// Registers the invite [claim]; registering an
  /// existing claim is a no-op.
  void createClaim(String claim) => _prepared.executePrepared(
    'INSERT OR IGNORE INTO claims VALUES (?)',
    [claim],
  );

  /// Deletes the invite [claim], for example once it
  /// has been redeemed.
  void deleteClaim(String claim) =>
      _prepared.executePrepared('DELETE FROM claims WHERE claim = ?', [claim]);

  /// Whether [claim] is a pending invite claim.
  bool isValidClaim(String claim) => _prepared.selectPrepared(
    'SELECT 1 FROM claims WHERE claim = ?',
    [claim],
  ).isNotEmpty;

  /// Total pending claims, for the cap on automatic
  /// minting per kind 28935 REQ (see limits.dart).
  /// `COUNT(*)` over the primary key is cheap and only
  /// runs when minting, not per event.
  int claimCount() =>
      _prepared
              .selectPrepared('SELECT COUNT(*) AS n FROM claims', const [])
              .first['n']
          as int;

  // --- NIP-62 vanish ---
  /// The `until` timestamp of the NIP-62 vanish request
  /// recorded for [pubkey], or null if there is none.
  /// Served from the in-memory cache: this runs on every
  /// event.
  int? vanishUntil(String pubkey) {
    final cache = _vanishCache ??= {
      for (final row in _prepared.selectPrepared(
        'SELECT pubkey, hasta FROM vanish',
        const [],
      ))
        row['pubkey'] as String: row['hasta'] as int,
    };
    return cache[pubkey];
  }

  /// Records a NIP-62 vanish request for [pubkey] valid
  /// until [until], keeping the raw event JSON
  /// [eventJson]. The stored `until` only ever grows:
  /// an older vanish never lowers it.
  void recordVanish(String pubkey, int until, String eventJson) {
    _prepared.executePrepared(
      'INSERT INTO vanish VALUES (?, ?, ?) ON CONFLICT(pubkey) '
      'DO UPDATE SET hasta = MAX(hasta, excluded.hasta), '
      'evento = excluded.evento',
      [pubkey, until, eventJson],
    );
    // Same MAX as the SQL: an older vanish never lowers it.
    final cache = _vanishCache;
    if (cache != null) {
      final previous = cache[pubkey];
      cache[pubkey] = previous == null || until > previous ? until : previous;
    }
  }

  // --- editable NIP-11 info (NIP-86 changerelay*) ---
  // In-memory cache like the lists: the info is served over
  // HTTP with no auth or rate limit on the main thread, and
  // each GET ran 4 unprepared SELECTs (name, description,
  // icon x2, ~8 µs of SQL parsing each) competing with the
  // WS REQs — measured with an external bench:
  // flooding GETs took an honest REQ's median from ~0.4 to
  // ~6 ms. The info only changes through setInfo (NIP-86
  // RPC), which updates the cache; a seeded database loads
  // on first use.
  Map<String, String>? _infoCache;

  /// The editable NIP-11 info value stored under [key]
  /// (for example `name`, `description` or `icon`), or
  /// null if none was set. Served from the in-memory
  /// cache: the info document is served over HTTP on the
  /// main thread.
  String? info(String key) {
    final cache = _infoCache ??= {
      for (final row in _prepared.selectPrepared(
        'SELECT clave, valor FROM relay_info',
        const [],
      ))
        row['clave'] as String: row['valor'] as String,
    };
    return cache[key];
  }

  /// Sets the editable NIP-11 info [key] to [value]
  /// (the NIP-86 `changerelay*` methods), updating the
  /// cache so the next info request sees it at once.
  void setInfo(String key, String value) {
    _prepared.executePrepared(
      'INSERT INTO relay_info VALUES (?, ?) ON CONFLICT(clave) '
      'DO UPDATE SET valor = excluded.valor',
      [key, value],
    );
    _infoCache?[key] = value;
  }
}
