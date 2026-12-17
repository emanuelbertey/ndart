/// Real SQLite persistence (the sqlite3 package, FFI to
/// libsqlite3).
///
/// This class is a facade: the implementation lives in one
/// class per responsibility — [SentenciasPreparadas]
/// (sqlite_preparadas.dart), [EsquemaSqlite]
/// (esquema_sqlite.dart), [GuardadoSqlite]
/// (guardado_sqlite.dart), [BorradosSqlite]
/// (borrados_sqlite.dart), [ConsultasSqlite]
/// (consultas_sqlite.dart) with [VentanaBusqueda]
/// (ventana_busqueda.dart), [ConteosSqlite]
/// (conteos_sqlite.dart) and [PortonesSqlite]
/// (portones_sqlite.dart) — and this class composes and
/// delegates to them, keeping the same public API.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'borrados_sqlite.dart';
import 'consultas_sqlite.dart';
import 'conteos_sqlite.dart';
import 'database_encryption.dart';
import 'esquema_sqlite.dart';
import 'event.dart';
import 'filter.dart';
import 'guardado_sqlite.dart';
import 'portones_sqlite.dart';
import 'relay_config.dart';
import 'sqlite_pragmas.dart';
import 'sqlite_preparadas.dart';
import 'ventana_busqueda.dart';

/// SQLite-backed event store. Open it with
/// [SqliteStore.open] and hand it to `RelayNostr`.
///
/// Constructor from an already open [Database];
/// [config] defaults to the current relay configuration.
/// Most callers should use [SqliteStore.open] instead.
class SqliteStore {
  SqliteStore(this._db, [RelayConfig? config])
      : config = config ?? RelayConfig.current,
        _preparadas = SentenciasPreparadas(_db, config ?? RelayConfig.current),
        _portones = PortonesSqlite(_db) {
    _borrados = BorradosSqlite(_db, _preparadas);
    _guardado = GuardadoSqlite(_db, _preparadas, _borrados);
    _consultas = ConsultasSqlite(_preparadas, _portones,
        VentanaBusqueda(_preparadas), _borrados.purgeExpired, config);
    _conteos = ConteosSqlite(
        _db, _preparadas, _portones, _borrados.purgeExpired, config);
  }

  final Database _db;

  /// RAM budget (RELAY_RAM_MB) of this store: it
  /// scales the statement/count caches and SQLite cache_size.
  final RelayConfig config;
  final SentenciasPreparadas _preparadas;
  final PortonesSqlite _portones;
  late final BorradosSqlite _borrados;
  late final GuardadoSqlite _guardado;
  late final ConsultasSqlite _consultas;
  late final ConteosSqlite _conteos;

  /// True when that id is already stored with that
  /// same signature, so re-verifying Schnorr on every
  /// re-publication would be repeated work (relays receive
  /// the same event from many clients). Only the signature
  /// check is skipped; every other rule (bans, expiration,
  /// protected events, deletions) still applies, in order.
  /// A different signature for the same id never takes this
  /// shortcut and is verified as usual. Measured with
  /// banco/bench_duplicado.py (10 connections x 50
  /// duplicates): 699 duplicates/s re-verifying, 4,340/s
  /// with the shortcut.
  bool alreadyStoredWithSignature(String id, String sig) =>
      _preparadas.existeConFirma.select([id, sig]).isNotEmpty;

  /// True when [e] is exactly the event already stored
  /// under that id: same pubkey, created_at, kind, tags,
  /// content and sig, compared field by field against the
  /// row. It already passed hash, signature and shape
  /// validators when it entered, so the handler may skip
  /// all three (validateWithoutSignature serializes and
  /// hashes the whole event: 1.9 ms with 1,500 tags and
  /// 40 KB of content, and the shape-validator chain
  /// another 1.4 ms scanning the tags, measured on the
  /// main thread; banco/bench_duplicado_cadena.py).
  /// State- or time-dependent rules (bans, expiration,
  /// protected events, deletions, groups) still apply, in
  /// order. A stored id with any field different never
  /// takes this shortcut: it goes through full validation,
  /// where the hash does not match and it is rejected.
  bool isExactDuplicate(Event e) {
    final filas = _preparadas.filaPorId.select([e.id]);
    if (filas.isEmpty) return false;
    final f = filas.first;
    if (f['pubkey'] != e.pubkey ||
        f['created_at'] != e.createdAt ||
        f['kind'] != e.kind ||
        f['sig'] != e.sig ||
        f['content'] != e.content) {
      return false;
    }
    final guardados = jsonDecode(f['tags'] as String) as List;
    if (guardados.length != e.tags.length) return false;
    for (var i = 0; i < guardados.length; i++) {
      final a = guardados[i] as List;
      final b = e.tags[i];
      if (a.length != b.length) return false;
      for (var j = 0; j < a.length; j++) {
        if (a[j] != b[j]) return false;
      }
    }
    return true;
  }

  /// Direct database access for management code
  /// (NIP-43/62/86 tables live in the same database).
  Database get db => _db;

  /// Opens (creating it if needed) the SQLite database at
  /// [path], applies the speed pragmas, creates
  /// the event tables and runs the schema migrations in
  /// user_version order before returning the store.
  ///
  /// The database stays plaintext, exactly as before;
  /// opening an encrypted file this way fails with
  /// [DatabaseEncryptionException] instead of a raw SQLite
  /// error. For an encrypted database use
  /// [SqliteStore.openEncrypted].
  factory SqliteStore.open(String path, [RelayConfig? config]) =>
      SqliteStore._open(path, config, null, false);

  /// Opens the database at [path] encrypted at rest with
  /// ChaCha20-Poly1305 (see [DatabaseEncryption]): a new
  /// file is created encrypted, an already encrypted file
  /// needs the same passphrase, and an existing plaintext
  /// file is refused unless [migratePlaintextDatabase] is
  /// true, in which case it is encrypted in place first,
  /// keeping its events. A wrong passphrase fails with
  /// [DatabaseEncryptionException]. Nothing is ever deleted
  /// on failure.
  factory SqliteStore.openEncrypted(
    String path,
    DatabaseEncryption encryption, {
    RelayConfig? config,
    bool migratePlaintextDatabase = false,
  }) =>
      SqliteStore._open(path, config, encryption, migratePlaintextDatabase);

  factory SqliteStore._open(String path, RelayConfig? config,
      DatabaseEncryption? encryption, bool migratePlaintextDatabase) {
    if (encryption != null && isPlaintextDatabaseFile(path)) {
      if (!migratePlaintextDatabase) {
        throw DatabaseEncryptionException(
            '$path is a plaintext database but encryption is '
            'on; encrypt it in place first '
            '(migratePlaintextDatabase: true, or the '
            '--migrate-plaintext-database flag), or start '
            'with a new file');
      }
      migratePlaintextDatabaseFile(path, encryption);
    }
    final db = sqlite3.open(path);
    try {
      if (encryption != null) applyDatabaseEncryption(db, encryption);
      // Read the schema once before writing anything: an
      // encrypted file opened without its key (or a corrupt
      // file) fails here with a clear error, untouched.
      db.select('SELECT count(*) FROM sqlite_master');
    } on SqliteException {
      db.close();
      throw DatabaseEncryptionException(
          'cannot open $path: it is encrypted (pass the '
          'DatabaseEncryption key) or it is not a SQLite '
          'database');
    } catch (_) {
      db.close();
      rethrow;
    }
    aplicarPragmasVelocidad(db, config);
    crearTablasEventos(db);
    final almacen = SqliteStore(db, config);
    final esquema =
        EsquemaSqlite(db, almacen._preparadas, almacen._borrados.purgeExpired);
    // Order by user_version: tags is 1 and expiration is 2;
    // reversed, 2 would cover up the tag backfill of an old
    // database that has not done it yet.
    esquema.migrarTags();
    esquema.migrarExpiracion();
    esquema.migrarTagsFecha();
    esquema.migrarIndicesExpiracion();
    esquema.migrarBusqueda();
    return almacen;
  }

  /// NIP-40: deletes already-expired events from SQLite
  /// and returns how many were removed. With [limite], at
  /// most that batch (queries purge this way, in
  /// tandaPurgaExpirados batches, filtering expiration in
  /// SQL meanwhile); without [limite], all of them.
  int purgeExpired([int? nowSeconds, int? limite]) =>
      _borrados.purgeExpired(nowSeconds, limite);

  /// True when the event was stored, false when it
  /// already existed or a newer replaceable/addressable
  /// event superseded it (NIP-01).
  bool save(Event e) => _guardado.save(e);

  /// NIP-09: true when the author already asked
  /// for this event to be deleted.
  bool isDeleted(Event e) => _borrados.isDeleted(e);

  /// Applies a kind 5 deletion request (NIP-09).
  /// Returns null when applied, or the reason when not.
  String? applyDeletion(Event e) => _borrados.applyDeletion(e);

  /// NIP-62: deletes everything by [pubkey] up to
  /// [hasta], plus kind 1059 gift wraps p-tagging it.
  /// Returns how many events were removed.
  int applyVanish(String pubkey, int hasta) =>
      _borrados.applyVanish(pubkey, hasta);

  /// Queries events by [filtros], entirely in SQL (see
  /// consultas_sqlite.dart).
  /// [autenticados] holds pubkeys authenticated on the
  /// connection; [ocultarGrupos] and [ocultarMetadatosGrupos]
  /// hide group content/metadata the caller may not see.
  List<Event> query(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.query(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Like [query], plus the NIP-67 `more` hint
  /// telling whether more matching events exist.
  ({List<Event> eventos, bool? hayMas}) consultarConMas(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Like [consultarConMas], but each event comes
  /// back as JSON text assembled by SQLite itself.
  ({List<String> textos, bool? hayMas}) consultarTextosConMas(
          List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarTextosConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Like [consultarTextosConMas], but only ids.
  ({List<String> ids, bool? hayMas}) consultarIdsConMas(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarIdsConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// JSON text of each event in [ids], keyed by id.
  Map<String, String> textsByIds(List<String> ids) =>
      _consultas.textsByIds(ids);

  /// Like [textsByIds] but as UTF-8 bytes built by SQLite,
  /// to send without re-encoding (see consultas_sqlite.dart).
  Map<String, Uint8List> bytesByIds(List<String> ids) =>
      _consultas.bytesByIds(ids);

  /// NIP-45: exact count of events matching [filtros],
  /// with the same visibility rules as [query].
  int count(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.count(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// NIP-67 `auth` hint: is anything matching
  /// [filtros] hidden because the client is not authenticated?
  bool hasAuthHidden(List<Filter> filtros,
          {Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.hasAuthHidden(filtros,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// (created_at, id) records matching [filtro],
  /// capped at [limite], for NIP-77 negentropy sync.
  List<(int, String)> records(Filter filtro,
          {required int limite,
          Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.records(filtro,
          limite: limite,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Total number of events currently stored.
  int get totalCount => _conteos.totalCount;

  /// Runs PRAGMA optimize, closes the prepared
  /// statements and then the database. Do not use the store
  /// afterwards.
  void close() {
    // PRAGMA optimize: a bounded ANALYZE if worthwhile, so
    // the planner has statistics (sqlite.org/pragma.html).
    _db.execute('PRAGMA optimize');
    _preparadas.close();
    _db.close();
  }
}
