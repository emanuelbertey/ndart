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
library;

import 'package:sqlite3/sqlite3.dart';

import 'borrados_sqlite.dart';
import 'consultas_sqlite.dart';
import 'conteos_sqlite.dart';
import 'esquema_sqlite.dart';
import 'evento.dart';
import 'filtro.dart';
import 'guardado_sqlite.dart';
import 'portones_sqlite.dart';
import 'config_relay.dart';
import 'sqlite_pragmas.dart';
import 'sqlite_preparadas.dart';
import 'ventana_busqueda.dart';

/// SQLite-backed event store. Open it with
/// [AlmacenSqlite.abrir] and hand it to `RelayNostr`.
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
  bool yaGuardadoConFirma(String id, String sig) =>
      _preparadas.existeConFirma.select([id, sig]).isNotEmpty;

  /// Acceso para Gestion (tablas NIP-43/62/86 en la misma base).
  Database get db => _db;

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
    esquema.migrarBusqueda();
    return almacen;
  }

  /// NIP-40: borra de SQLite lo ya expirado. Devuelve cuántos.
  int purgarExpirados([int? ahoraSegundos]) =>
      _borrados.purgarExpirados(ahoraSegundos);

  /// true si se guardó, false si ya existía o quedó reemplazado
  /// por uno más nuevo (reemplazable/direccionable, NIP-01).
  bool guardar(Evento e) => _guardado.guardar(e);

  /// NIP-09: true si el autor ya pidió borrar este evento.
  bool estaBorrado(Evento e) => _borrados.estaBorrado(e);

  /// Aplica un kind 5 (NIP-09). null si se aplicó, motivo si no.
  String? aplicarBorrado(Evento e) => _borrados.aplicarBorrado(e);

  /// NIP-62: borra todo lo del autor hasta [hasta] y los gift
  /// wraps 1059 que lo p-taguean. Devuelve cuántos cayeron.
  int aplicarVanish(String pubkey, int hasta) =>
      _borrados.aplicarVanish(pubkey, hasta);

  /// Consulta con filtros, todo en SQL (ver consultas_sqlite.dart).
  List<Evento> consultar(List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultar(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Como [consultar], con pista `more` de NIP-67.
  ({List<Evento> eventos, bool? hayMas}) consultarConMas(List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Como [consultarConMas] con el JSON armado por SQLite.
  ({List<String> textos, bool? hayMas}) consultarTextosConMas(
          List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarTextosConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Como [consultarTextosConMas] pero solo los ids.
  ({List<String> ids, bool? hayMas}) consultarIdsConMas(List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultas.consultarIdsConMas(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// JSON de cada evento de [ids], por id.
  Map<String, String> textosPorIds(List<String> ids) =>
      _consultas.textosPorIds(ids);

  /// NIP-45: cuántos eventos matchean los filtros, exacto.
  int contar(List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.contar(filtros,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// NIP-67 pista `auth`: ¿hay algo oculto por no autenticar?
  bool hayOcultosPorAuth(List<Filtro> filtros,
          {Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.hayOcultosPorAuth(filtros,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Registros (created_at, id) para negentropy NIP-77.
  List<(int, String)> registros(Filtro filtro,
          {required int limite,
          Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _conteos.registros(filtro,
          limite: limite,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  int get cantidad => _conteos.cantidad;

  void cerrar() {
    // PRAGMA optimize: ANALYZE acotado si conviene, para que el
    // planificador tenga estadísticas (sqlite.org/pragma.html).
    _db.execute('PRAGMA optimize');
    _preparadas.cerrar();
    _db.close();
  }
}
