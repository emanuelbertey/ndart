/// Estado de gestión del relay en SQLite: bans/allows (NIP-86),
/// miembros/roles/claims (NIP-43), vanish (NIP-62) e info NIP-11
/// editable. Tablas propias, separadas de `events`.
///
/// Relay management state in SQLite: bans/allows (NIP-86),
/// members/roles/claims (NIP-43), vanish requests (NIP-62)
/// and editable NIP-11 info. Its own tables, separate from
/// `events`.
library;

import 'package:sqlite3/sqlite3.dart';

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
class Gestion {
  /// Creates the management tables if they do not exist
  /// yet, on the shared relay [Database].
  Gestion(this._db) {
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

  // Cache en memoria de las listas y del vanish: el handler de
  // EVENT chequea banpubkey/banevent/disallowkind/allowpubkey y
  // vanishHasta en CADA evento, en el hilo principal, y cada
  // _db.select prepara la sentencia de nuevo (~8 µs): 5 chequeos
  // = ~42 µs/EVENT medidos con banco/bench_gestion.dart, ~18 %
  // del costo total de un duplicado (234 µs). Las listas cambian
  // solo por RPC NIP-86 (poner/quitar acá mismo), así que el
  // cache se carga perezoso por tipo y se actualiza en cada
  // escritura; SQLite sigue siendo la fuente persistente y un
  // relay que arranca sobre una base sembrada lo carga al primer
  // uso. listar()/claves() quedan en SQL: son del RPC, no del
  // camino caliente, y necesitan la razón.
  final _cacheListas = <String, Set<String>>{};
  Map<String, int>? _cacheVanish;

  Set<String> _lista(String tipo) => _cacheListas.putIfAbsent(
      tipo,
      () => {
            for (final f in _db
                .select('SELECT clave FROM gestion WHERE tipo = ?', [tipo]))
              f['clave'] as String,
          });

  // --- listas genéricas NIP-86: tipo = banpubkey/allowpubkey/... ---
  /// Adds [clave] to the NIP-86 list named [tipo] (for
  /// example `banpubkey`, `allowpubkey`, `banevent`,
  /// `allowkind` or `disallowkind`), with an optional
  /// human-readable [razon] (reason). Adding an existing
  /// entry updates its reason.
  void poner(String tipo, String clave, [String razon = '']) {
    _db.execute(
        'INSERT INTO gestion (tipo, clave, razon) VALUES (?, ?, ?) '
        'ON CONFLICT(tipo, clave) DO UPDATE SET razon = excluded.razon',
        [tipo, clave, razon]);
    _cacheListas[tipo]?.add(clave);
  }

  /// Removes [clave] from the list named [tipo]; removing
  /// an absent entry is a no-op.
  void quitar(String tipo, String clave) {
    _db.execute(
        'DELETE FROM gestion WHERE tipo = ? AND clave = ?', [tipo, clave]);
    _cacheListas[tipo]?.remove(clave);
  }

  /// Whether [clave] is on the list named [tipo]. Served
  /// from the in-memory cache: this runs on every event.
  bool tiene(String tipo, String clave) => _lista(tipo).contains(clave);

  /// Every entry of the list named [tipo], ordered by
  /// key, as maps with [campo] holding the key and
  /// `reason` holding its reason — the shape the NIP-86
  /// RPC returns.
  List<Map<String, String>> listar(String tipo, String campo) => [
        for (final f in _db.select(
            'SELECT clave, razon FROM gestion WHERE tipo = ? ORDER BY clave',
            [tipo]))
          {campo: f['clave'] as String, 'reason': f['razon'] as String},
      ];

  /// Just the keys of the list named [tipo], ordered.
  List<String> claves(String tipo) =>
      [for (final m in listar(tipo, 'clave')) m['clave']!];

  /// ¿Hay al menos una clave de [tipo]? Sale del cache en
  /// memoria (ver arriba): antes era una existencia `LIMIT 1`
  /// por evento, que ya había bajado el OK de 164,9 a 2,79 ms
  /// con la allowlist de 50.000 de banco/bench_allowlist.py
  /// frente a cargar la lista entera en cada EVENT.
  /// Whether the list named [tipo] has at least one
  /// entry. Served from the in-memory cache (see above):
  /// this used to be a `LIMIT 1` existence query per
  /// event, which had already cut the OK time from
  /// 164.9 ms to 2.79 ms with the 50,000-entry allowlist
  /// of banco/bench_allowlist.py, versus loading the
  /// whole list on every EVENT.
  bool hayAlguno(String tipo) => _lista(tipo).isNotEmpty;

  // --- NIP-43 miembros / roles / claims ---
  /// Whether [pubkey] is a NIP-43 relay member.
  bool esMiembro(String pubkey) => _db
      .select('SELECT 1 FROM miembros WHERE pubkey = ?', [pubkey]).isNotEmpty;

  /// Adds [pubkey] as a member; adding an existing
  /// member is a no-op and keeps its role.
  void agregarMiembro(String pubkey) => _db
      .execute('INSERT OR IGNORE INTO miembros (pubkey) VALUES (?)', [pubkey]);

  /// Removes [pubkey] from the members.
  void quitarMiembro(String pubkey) =>
      _db.execute('DELETE FROM miembros WHERE pubkey = ?', [pubkey]);

  /// All members ordered by pubkey, each as a
  /// (pubkey, role id) record; the role is null when the
  /// member has none assigned.
  List<(String, String?)> miembros() => [
        for (final f
            in _db.select('SELECT pubkey, rol FROM miembros ORDER BY pubkey'))
          (f['pubkey'] as String, f['rol'] as String?),
      ];

  /// Creates or updates the NIP-43 role [id] with its
  /// [label], [descripcion] (description), [color] and
  /// [orden] (display order); any of them may be null.
  void guardarRol(String id, String? label, String? descripcion, int? color,
          int? orden) =>
      _db.execute(
          'INSERT INTO roles VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) '
          'DO UPDATE SET label=excluded.label, descripcion=excluded.description, '
          'color=excluded.color, orden=excluded.orden',
          [id, label, descripcion, color, orden]);

  /// Deletes the role [id] and clears it from every
  /// member that had it assigned.
  void borrarRol(String id) {
    _db.execute('DELETE FROM roles WHERE id = ?', [id]);
    _db.execute('UPDATE miembros SET rol = NULL WHERE rol = ?', [id]);
  }

  /// Whether a role with id [id] exists.
  bool rolExiste(String id) =>
      _db.select('SELECT 1 FROM roles WHERE id = ?', [id]).isNotEmpty;

  /// Assigns role [rol] to [pubkey], adding it as a
  /// member first if needed; a null [rol] clears the
  /// member's role.
  void asignarRol(String pubkey, String? rol) {
    agregarMiembro(pubkey);
    _db.execute('UPDATE miembros SET rol = ? WHERE pubkey = ?', [rol, pubkey]);
  }

  /// All pending NIP-43 invite claims, ordered.
  List<String> claims() => [
        for (final f in _db.select('SELECT claim FROM claims ORDER BY claim'))
          f['claim'] as String
      ];

  /// Registers the invite [claim]; registering an
  /// existing claim is a no-op.
  void crearClaim(String claim) =>
      _db.execute('INSERT OR IGNORE INTO claims VALUES (?)', [claim]);

  /// Deletes the invite [claim], for example once it
  /// has been redeemed.
  void borrarClaim(String claim) =>
      _db.execute('DELETE FROM claims WHERE claim = ?', [claim]);

  /// Whether [claim] is a pending invite claim.
  bool claimValido(String claim) =>
      _db.select('SELECT 1 FROM claims WHERE claim = ?', [claim]).isNotEmpty;

  /// Claims pendientes en total, para el tope de acuñación
  /// automática por REQ 28935 (ver limites.dart). COUNT(*) sobre
  /// la PK es barato y solo corre al acuñar, no por evento.
  /// Total pending claims, for the cap on automatic
  /// minting per kind 28935 REQ (see limites.dart).
  /// `COUNT(*)` over the primary key is cheap and only
  /// runs when minting, not per event.
  int cantidadClaims() =>
      _db.select('SELECT COUNT(*) AS n FROM claims').first['n'] as int;

  // --- NIP-62 vanish ---
  /// The `until` timestamp of the NIP-62 vanish request
  /// recorded for [pubkey], or null if there is none.
  /// Served from the in-memory cache: this runs on every
  /// event.
  int? vanishHasta(String pubkey) {
    final cache = _cacheVanish ??= {
      for (final f in _db.select('SELECT pubkey, hasta FROM vanish'))
        f['pubkey'] as String: f['hasta'] as int,
    };
    return cache[pubkey];
  }

  /// Records a NIP-62 vanish request for [pubkey] valid
  /// until [hasta], keeping the raw event JSON
  /// [eventoJson]. The stored `until` only ever grows:
  /// an older vanish never lowers it.
  void registrarVanish(String pubkey, int hasta, String eventoJson) {
    _db.execute(
        'INSERT INTO vanish VALUES (?, ?, ?) ON CONFLICT(pubkey) '
        'DO UPDATE SET hasta = MAX(hasta, excluded.hasta), '
        'evento = excluded.evento',
        [pubkey, hasta, eventoJson]);
    // Mismo MAX que el SQL: un vanish viejo no baja el hasta.
    final cache = _cacheVanish;
    if (cache != null) {
      final previo = cache[pubkey];
      cache[pubkey] = previo == null || hasta > previo ? hasta : previo;
    }
  }

  // --- info NIP-11 editable (NIP-86 changerelay*) ---
  // Cache en memoria como las listas: la info se sirve por HTTP
  // sin auth ni rate limit en el hilo principal, y cada GET
  // hacía 4 SELECT sin preparar (name, description, icon x2,
  // ~8 µs de parseo SQL cada uno) compitiendo con los REQ por
  // WS — medido con banco/bench_nip11_http.py: inundar GET
  // llevaba la mediana de un REQ honesto de ~0,4 a ~6 ms. La
  // info cambia solo por ponerInfo (RPC NIP-86), que actualiza
  // el cache; una base sembrada se carga al primer uso.
  Map<String, String>? _cacheInfo;

  /// The editable NIP-11 info value stored under
  /// [clave] (for example `name`, `description` or
  /// `icon`), or null if none was set. Served from the
  /// in-memory cache: the info document is served over
  /// HTTP on the main thread.
  String? info(String clave) {
    final cache = _cacheInfo ??= {
      for (final f in _db.select('SELECT clave, valor FROM relay_info'))
        f['clave'] as String: f['valor'] as String,
    };
    return cache[clave];
  }

  /// Sets the editable NIP-11 info [clave] to [valor]
  /// (the NIP-86 `changerelay*` methods), updating the
  /// cache so the next info request sees it at once.
  void ponerInfo(String clave, String valor) {
    _db.execute(
        'INSERT INTO relay_info VALUES (?, ?) ON CONFLICT(clave) '
        'DO UPDATE SET valor = excluded.valor',
        [clave, valor]);
    _cacheInfo?[clave] = valor;
  }
}
