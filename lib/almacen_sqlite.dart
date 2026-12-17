/// Persistencia SQLite real (paquete sqlite3, FFI a libsqlite3).
///
/// Fachada: la implementación vive en clases por responsabilidad
/// — [SentenciasPreparadas] (sqlite_preparadas.dart),
/// [EsquemaSqlite] (esquema_sqlite.dart), [GuardadoSqlite]
/// (guardado_sqlite.dart), [BorradosSqlite]
/// (borrados_sqlite.dart), [ConsultasSqlite]
/// (consultas_sqlite.dart) con [VentanaBusqueda]
/// (ventana_busqueda.dart), [ConteosSqlite]
/// (conteos_sqlite.dart) y [PortonesSqlite]
/// (portones_sqlite.dart) — y esta clase las compone y delega,
/// con la misma API pública de siempre.
///
/// English: real SQLite persistence (the sqlite3 package, FFI
/// to libsqlite3). This class is a facade: the implementation
/// lives in one class per responsibility (prepared statements,
/// schema/migrations, saving, deletions, queries, counts and
/// group gates, each in its own file) and this class composes
/// and delegates to them, keeping the same public API.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'borrados_sqlite.dart';
import 'consultas_sqlite.dart';
import 'conteos_sqlite.dart';
import 'esquema_sqlite.dart';
import 'event.dart';
import 'filter.dart';
import 'guardado_sqlite.dart';
import 'portones_sqlite.dart';
import 'config_relay.dart';
import 'sqlite_pragmas.dart';
import 'sqlite_preparadas.dart';
import 'ventana_busqueda.dart';

/// SQLite-backed event store. Open it with
/// [AlmacenSqlite.abrir] and hand it to `RelayNostr`.
/// English: constructor from an already open [Database];
/// [config] defaults to the current relay configuration.
/// Most callers should use [AlmacenSqlite.abrir] instead.
class AlmacenSqlite {
  AlmacenSqlite(this._db, [ConfigRelay? config])
      : config = config ?? ConfigRelay.actual,
        _preparadas = SentenciasPreparadas(_db, config ?? ConfigRelay.actual),
        _portones = PortonesSqlite(_db) {
    _borrados = BorradosSqlite(_db, _preparadas);
    _guardado = GuardadoSqlite(_db, _preparadas, _borrados);
    _consultas = ConsultasSqlite(_preparadas, _portones,
        VentanaBusqueda(_preparadas), _borrados.purgarExpirados, config);
    _conteos = ConteosSqlite(
        _db, _preparadas, _portones, _borrados.purgarExpirados, config);
  }

  final Database _db;

  /// Presupuesto de RAM (RELAY_RAM_MB) de este almacén: escala
  /// caches de sentencias/conteos y el cache_size de SQLite.
  /// English: RAM budget (RELAY_RAM_MB) of this store: it
  /// scales the statement/count caches and SQLite cache_size.
  final ConfigRelay config;
  final SentenciasPreparadas _preparadas;
  final PortonesSqlite _portones;
  late final BorradosSqlite _borrados;
  late final GuardadoSqlite _guardado;
  late final ConsultasSqlite _consultas;
  late final ConteosSqlite _conteos;

  /// true si ese id ya está guardado con esa misma firma: entró
  /// verificado cuando se guardó, así que re-verificar Schnorr
  /// en cada re-publicación es trabajo repetido (los relays
  /// reciben el mismo evento de muchos clientes). El handler
  /// saltea solo la firma; el resto de las reglas (bans,
  /// expiración, protegido, borrado) se sigue aplicando en
  /// orden. Una firma distinta para el mismo id no usa el
  /// atajo: se verifica como siempre. Medido con
  /// banco/bench_duplicado.py (10 conexiones x 50 duplicados):
  /// 699 duplicados/s re-verificando, 4.340/s con el atajo.
  /// English: true when that id is already stored with that
  /// same signature, so re-verifying Schnorr on every
  /// re-publication would be repeated work (relays receive
  /// the same event from many clients). Only the signature
  /// check is skipped; every other rule (bans, expiration,
  /// protected events, deletions) still applies, in order.
  /// A different signature for the same id never takes this
  /// shortcut and is verified as usual.
  bool yaGuardadoConFirma(String id, String sig) =>
      _preparadas.existeConFirma.select([id, sig]).isNotEmpty;

  /// true si [e] es exactamente el evento ya guardado con ese
  /// id: mismos pubkey, created_at, kind, tags, content y sig,
  /// comparados campo a campo contra la fila. Ese evento ya
  /// pasó hash, firma y validadores de forma cuando entró, así
  /// que el handler puede saltear los tres (validateWithoutSignature
  /// serializa y hashea el evento entero: 1,9 ms con 1.500
  /// tags y 40 KB de contenido, y la cadena de validadores de
  /// forma otros 1,4 ms escaneando los tags, medidos en el
  /// hilo principal; banco/bench_duplicado_cadena.py). Las
  /// reglas que dependen del estado o del tiempo (bans,
  /// expiración, protegido, borrado, grupos) se siguen
  /// aplicando en orden. Un id guardado con cualquier campo
  /// distinto no usa el atajo: va por la validación completa,
  /// donde el hash no cierra y se rechaza.
  ///
  /// English: true when [e] is exactly the event already
  /// stored under that id, field by field. It already passed
  /// hash, signature and shape validators when it entered, so
  /// the handler may skip all three; state- or time-dependent
  /// rules still apply, in order.
  bool esDuplicadoExacto(Event e) {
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

  /// Acceso para Gestion (tablas NIP-43/62/86 en la misma base).
  /// English: direct database access for management code
  /// (NIP-43/62/86 tables live in the same database).
  Database get db => _db;

  /// English: opens (creating it if needed) the SQLite
  /// database at [ruta], applies the speed pragmas, creates
  /// the event tables and runs the schema migrations in
  /// user_version order before returning the store.
  factory AlmacenSqlite.abrir(String ruta, [ConfigRelay? config]) {
    final db = sqlite3.open(ruta);
    aplicarPragmasVelocidad(db, config);
    crearTablasEventos(db);
    final almacen = AlmacenSqlite(db, config);
    final esquema = EsquemaSqlite(
        db, almacen._preparadas, almacen._borrados.purgarExpirados);
    // Orden por user_version: tags es la 1 y expiración la 2;
    // al revés, la 2 taparía el backfill de tags de una base
    // vieja que todavía no lo hizo.
    esquema.migrarTags();
    esquema.migrarExpiracion();
    esquema.migrarTagsFecha();
    esquema.migrarIndicesExpiracion();
    esquema.migrarBusqueda();
    return almacen;
  }

  /// NIP-40: borra de SQLite lo ya expirado. Devuelve cuántos.
  /// Con [limite] borra como mucho esa tanda (las consultas
  /// purgan así, de a tandaPurgaExpirados, y filtran la
  /// expiración en SQL mientras tanto); sin [limite], todo.
  /// English: NIP-40: deletes already-expired events from
  /// SQLite and returns how many were removed; with [limite]
  /// at most that batch, without it all of them.
  int purgarExpirados([int? ahoraSegundos, int? limite]) =>
      _borrados.purgarExpirados(ahoraSegundos, limite);

  /// true si se guardó, false si ya existía o quedó reemplazado
  /// por uno más nuevo (reemplazable/direccionable, NIP-01).
  /// English: true when the event was stored, false when it
  /// already existed or a newer replaceable/addressable
  /// event superseded it (NIP-01).
  bool guardar(Event e) => _guardado.guardar(e);

  /// NIP-09: true si el autor ya pidió borrar este evento.
  /// English: NIP-09: true when the author already asked
  /// for this event to be deleted.
  bool estaBorrado(Event e) => _borrados.estaBorrado(e);

  /// Aplica un kind 5 (NIP-09). null si se aplicó, motivo si no.
  /// English: applies a kind 5 deletion request (NIP-09).
  /// Returns null when applied, or the reason when not.
  String? aplicarBorrado(Event e) => _borrados.aplicarBorrado(e);

  /// NIP-62: borra todo lo del autor hasta [hasta] y los gift
  /// wraps 1059 que lo p-taguean. Devuelve cuántos cayeron.
  /// English: NIP-62: deletes everything by [pubkey] up to
  /// [hasta], plus kind 1059 gift wraps p-tagging it.
  /// Returns how many events were removed.
  int aplicarVanish(String pubkey, int hasta) =>
      _borrados.aplicarVanish(pubkey, hasta);

  /// Consulta con filtros, todo en SQL (ver consultas_sqlite.dart).
  /// English: queries events by [filtros], entirely in SQL.
  /// [autenticados] holds pubkeys authenticated on the
  /// connection; [ocultarGrupos] and [ocultarMetadatosGrupos]
  /// hide group content/metadata the caller may not see.
  List<Event> consultar(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultar(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Como [consultar], con pista `more` de NIP-67.
  /// English: like [consultar], plus the NIP-67 `more` hint
  /// telling whether more matching events exist.
  ({List<Event> eventos, bool? hayMas}) consultarConMas(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Como [consultarConMas] con el JSON armado por SQLite.
  /// English: like [consultarConMas], but each event comes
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

  /// Como [consultarTextosConMas] pero solo los ids.
  /// English: like [consultarTextosConMas], but only ids.
  ({List<String> ids, bool? hayMas}) consultarIdsConMas(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarIdsConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// JSON de cada evento de [ids], por id.
  /// English: JSON text of each event in [ids], keyed by id.
  Map<String, String> textosPorIds(List<String> ids) =>
      _consultas.textosPorIds(ids);

  /// Como [textosPorIds] pero en bytes UTF-8 de SQLite, para
  /// mandar sin re-codificar (ver consultas_sqlite.dart).
  /// English: like [textosPorIds] but as UTF-8 bytes built by
  /// SQLite, to send without re-encoding.
  Map<String, Uint8List> bytesPorIds(List<String> ids) =>
      _consultas.bytesPorIds(ids);

  /// NIP-45: cuántos eventos matchean los filtros, exacto.
  /// English: NIP-45: exact count of events matching
  /// [filtros], with the same visibility rules as [consultar].
  int contar(List<Filter> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.contar(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// NIP-67 pista `auth`: ¿hay algo oculto por no autenticar?
  /// English: NIP-67 `auth` hint: is anything matching
  /// [filtros] hidden because the client is not authenticated?
  bool hayOcultosPorAuth(List<Filter> filtros,
          {Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.hayOcultosPorAuth(filtros,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Registros (created_at, id) para negentropy NIP-77.
  /// English: (created_at, id) records matching [filtro],
  /// capped at [limite], for NIP-77 negentropy sync.
  List<(int, String)> registros(Filter filtro,
          {required int limite,
          Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.registros(filtro,
          limite: limite,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// English: total number of events currently stored.
  int get cantidad => _conteos.cantidad;

  /// English: runs PRAGMA optimize, closes the prepared
  /// statements and then the database. Do not use the store
  /// afterwards.
  void cerrar() {
    // PRAGMA optimize: ANALYZE acotado si conviene, para que el
    // planificador tenga estadísticas (sqlite.org/pragma.html).
    _db.execute('PRAGMA optimize');
    _preparadas.cerrar();
    _db.close();
  }
}
