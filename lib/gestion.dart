/// Estado de gestión del relay en SQLite: bans/allows (NIP-86),
/// miembros/roles/claims (NIP-43), vanish (NIP-62) e info NIP-11
/// editable. Tablas propias, separadas de `events`.
library;

import 'package:sqlite3/sqlite3.dart';

class Gestion {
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
  void poner(String tipo, String clave, [String razon = '']) {
    _db.execute(
        'INSERT INTO gestion (tipo, clave, razon) VALUES (?, ?, ?) '
        'ON CONFLICT(tipo, clave) DO UPDATE SET razon = excluded.razon',
        [tipo, clave, razon]);
    _cacheListas[tipo]?.add(clave);
  }

  void quitar(String tipo, String clave) {
    _db.execute(
        'DELETE FROM gestion WHERE tipo = ? AND clave = ?', [tipo, clave]);
    _cacheListas[tipo]?.remove(clave);
  }

  bool tiene(String tipo, String clave) => _lista(tipo).contains(clave);
  List<Map<String, String>> listar(String tipo, String campo) => [
        for (final f in _db.select(
            'SELECT clave, razon FROM gestion WHERE tipo = ? ORDER BY clave',
            [tipo]))
          {campo: f['clave'] as String, 'reason': f['razon'] as String},
      ];
  List<String> claves(String tipo) =>
      [for (final m in listar(tipo, 'clave')) m['clave']!];

  /// ¿Hay al menos una clave de [tipo]? Sale del cache en
  /// memoria (ver arriba): antes era una existencia `LIMIT 1`
  /// por evento, que ya había bajado el OK de 164,9 a 2,79 ms
  /// con la allowlist de 50.000 de banco/bench_allowlist.py
  /// frente a cargar la lista entera en cada EVENT.
  bool hayAlguno(String tipo) => _lista(tipo).isNotEmpty;

  // --- NIP-43 miembros / roles / claims ---
  bool esMiembro(String pubkey) => _db
      .select('SELECT 1 FROM miembros WHERE pubkey = ?', [pubkey]).isNotEmpty;
  void agregarMiembro(String pubkey) => _db
      .execute('INSERT OR IGNORE INTO miembros (pubkey) VALUES (?)', [pubkey]);
  void quitarMiembro(String pubkey) =>
      _db.execute('DELETE FROM miembros WHERE pubkey = ?', [pubkey]);
  List<(String, String?)> miembros() => [
        for (final f
            in _db.select('SELECT pubkey, rol FROM miembros ORDER BY pubkey'))
          (f['pubkey'] as String, f['rol'] as String?),
      ];
  void guardarRol(String id, String? label, String? descripcion, int? color,
          int? orden) =>
      _db.execute(
          'INSERT INTO roles VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) '
          'DO UPDATE SET label=excluded.label, descripcion=excluded.descripcion, '
          'color=excluded.color, orden=excluded.orden',
          [id, label, descripcion, color, orden]);
  void borrarRol(String id) {
    _db.execute('DELETE FROM roles WHERE id = ?', [id]);
    _db.execute('UPDATE miembros SET rol = NULL WHERE rol = ?', [id]);
  }

  bool rolExiste(String id) =>
      _db.select('SELECT 1 FROM roles WHERE id = ?', [id]).isNotEmpty;
  void asignarRol(String pubkey, String? rol) {
    agregarMiembro(pubkey);
    _db.execute('UPDATE miembros SET rol = ? WHERE pubkey = ?', [rol, pubkey]);
  }

  List<String> claims() => [
        for (final f in _db.select('SELECT claim FROM claims ORDER BY claim'))
          f['claim'] as String
      ];
  void crearClaim(String claim) =>
      _db.execute('INSERT OR IGNORE INTO claims VALUES (?)', [claim]);
  void borrarClaim(String claim) =>
      _db.execute('DELETE FROM claims WHERE claim = ?', [claim]);
  bool claimValido(String claim) =>
      _db.select('SELECT 1 FROM claims WHERE claim = ?', [claim]).isNotEmpty;

  /// Claims pendientes en total, para el tope de acuñación
  /// automática por REQ 28935 (ver limites.dart). COUNT(*) sobre
  /// la PK es barato y solo corre al acuñar, no por evento.
  int cantidadClaims() =>
      _db.select('SELECT COUNT(*) AS n FROM claims').first['n'] as int;

  // --- NIP-62 vanish ---
  int? vanishHasta(String pubkey) {
    final cache = _cacheVanish ??= {
      for (final f in _db.select('SELECT pubkey, hasta FROM vanish'))
        f['pubkey'] as String: f['hasta'] as int,
    };
    return cache[pubkey];
  }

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

  String? info(String clave) {
    final cache = _cacheInfo ??= {
      for (final f in _db.select('SELECT clave, valor FROM relay_info'))
        f['clave'] as String: f['valor'] as String,
    };
    return cache[clave];
  }

  void ponerInfo(String clave, String valor) {
    _db.execute(
        'INSERT INTO relay_info VALUES (?, ?) ON CONFLICT(clave) '
        'DO UPDATE SET valor = excluded.valor',
        [clave, valor]);
    _cacheInfo?[clave] = valor;
  }
}
