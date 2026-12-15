/// Configuración del relay en TOML (`relay.toml`): todo lo
/// ajustable en un archivo — identidad NIP-11, presupuesto MB
/// de CADA cache por tipo, límites y espera de reconexión.
///
/// Emanuel (2026-12-14): "cada uno con su mb y se limpia el mas
/// viejo se va de la cache, uno por tipo separa mb para cache
/// de verificacion otro para grupos y asi, donde se configura
/// los limites y demas un toml o yaml" y "aqui limite de
/// mensaje 128k, el nombre del server, la version y el
/// software, aqui va todo lo ajustable, limite por ip, si se
/// desconecta una ip cuanto para reconectarlo 5 segundos".
///
/// Precedencia: entorno > relay.toml > defaults de este archivo.
/// Sin dependencias: parser propio del subconjunto TOML que
/// usamos (secciones [x], clave = número/bool/string/lista de
/// strings, comentarios #). Archivo inválido = aviso claro y
/// defaults, nunca crash. Ejemplo completo: relay.example.toml.
///
/// Relay configuration in TOML (`relay.toml`): everything
/// tunable in one file — the NIP-11 identity, the MB budget
/// of EACH cache per type, the limits and the reconnect
/// wait. Precedence: environment, then relay.toml, then the
/// defaults in this file. No dependencies: a small parser
/// for the TOML subset used here (sections, key = number /
/// bool / string / string list, `#` comments). An invalid
/// file means a clear warning and the defaults, never a
/// crash. Full example: relay.example.toml.
library;

import 'dart:io';

import 'ruta_config.dart';

/// Configuración efectiva del relay. Los defaults de cache
/// suman ~464 MB (sin contar la cola de salida, que es por
/// conexión): bajar todo a ~128 MB o subir a GB es editar los
/// números de [cache] en relay.toml, cada cache con su MB.
///
/// The effective relay configuration. The cache defaults add
/// up to about 464 MB (not counting the output queue, which
/// is per connection): lowering everything to about 128 MB
/// or raising it to GB is just editing the numbers in the
/// cache section of relay.toml, one MB budget per cache.
class ConfigRelay {
  /// Creates a configuration; every field defaults to the
  /// relay's built-in value, so `const ConfigRelay()` is
  /// the stock setup.

  const ConfigRelay({
    this.nombre = 'ndart',
    this.software = 'spacebit',
    this.version = '0.0.1',
    this.descripcion = 'Nostr relay in Dart + SQLite',
    this.iconoUrl,
    this.bannerUrl,
    this.contacto,
    this.urlPublica,
    this.admins = const {},
    this.powMinimo = 0,
    this.cacheVerificacionMb = 32,
    this.cacheGruposMb = 128,
    this.cacheConteosMb = 16,
    this.cachePreparadasMb = 16,
    this.colaSalidaMb = 16,
    this.cacheSqliteMb = 256,
    this.maxMensaje = 131072,
    this.maxSuscripciones = 20,
    this.maxFiltros = 10,
    this.maxValoresFiltro = 1000,
    this.maxLimit = 1000,
    this.maxTags = 2000,
    this.maxAutenticadosPorConexion = 16,
    this.maxConexionesPorIp = 100,
    this.maxConexiones = 1000,
    this.rafagaMensajes = 60,
    this.mensajesPorSegundo = 20,
    this.reconexionEsperaSegundos = 0,
    this.autoPush = false,
    this.relaysPublicacion = const [],
    this.intervaloPublicacionSegundos = 3600,
  });

  // [server] — identidad declarada en NIP-11. El nombre es el
  // valor inicial: NIP-86 changerelayname lo pisa en runtime
  // mientras el relay corre (gestion.info('name') manda).
  /// Relay name declared in NIP-11 (initial value; NIP-86
  /// changerelayname overrides it at runtime).
  final String nombre;

  /// Software name declared in NIP-11.
  final String software;

  /// Software version declared in NIP-11.
  final String version;

  /// Relay description declared in NIP-11.
  final String descripcion;

  /// URL de perfil del relay (NIP-11 `icon`), banner y contacto
  /// (NIP-11 `banner`/`contact`): se declaran solo si están
  /// configurados. NIP-86 changeicon/changedescription en
  /// runtime pisan estos valores mientras el relay corre.
  ///
  /// Relay profile icon URL (NIP-11 `icon`); declared only
  /// when configured. NIP-86 changeicon / changedescription
  /// override these values at runtime.
  final String? iconoUrl;

  /// Banner URL (NIP-11 `banner`), declared only when set.
  final String? bannerUrl;

  /// Contact (NIP-11 `contact`), declared only when set.
  final String? contacto;

  /// Public relay URL as configured, if any.
  final String? urlPublica;

  /// Admin pubkeys (hex) allowed to manage the relay.
  final Set<String> admins;

  /// Minimum proof-of-work difficulty (NIP-13) required.
  final int powMinimo;

  // [cache] — MB por tipo, desalojo LRU por bytes estimados
  // (cache_lru.dart). Verificación reparte su MB entre firmas
  // (1/2), tokens de delegación (1/4) y puntos de pubkey por
  // isolate (1/4): son tres caches del mismo tipo.
  /// MB for the verification caches, split between
  /// signatures (1/2), delegation tokens (1/4) and pubkey
  /// points per isolate (1/4).
  final int cacheVerificacionMb;

  /// MB for the NIP-29 group caches.
  final int cacheGruposMb;

  /// MB for the count caches.
  final int cacheConteosMb;

  /// MB for the prepared-statement caches.
  final int cachePreparadasMb;

  /// Cola de salida por conexión (no es cache compartido: cada
  /// conexión lenta retiene hasta esto).
  ///
  /// Output queue MB per connection (not a shared cache:
  /// each slow connection holds up to this much).
  final int colaSalidaMb;

  /// Cache de páginas de SQLite (PRAGMA cache_size).
  ///
  /// SQLite page cache MB (PRAGMA cache_size).
  final int cacheSqliteMb;

  // [limits]
  /// Maximum accepted message size in bytes.
  final int maxMensaje;

  /// Maximum subscriptions per connection.
  final int maxSuscripciones;

  /// Maximum filters per subscription.
  final int maxFiltros;

  /// Maximum values in one filter field.
  final int maxValoresFiltro;

  /// Maximum `limit` a filter may ask for.
  final int maxLimit;

  /// Maximum tags per event.
  final int maxTags;

  /// Maximum authenticated pubkeys per connection.
  final int maxAutenticadosPorConexion;

  /// Maximum simultaneous connections from one IP.
  final int maxConexionesPorIp;

  /// Maximum simultaneous connections overall.
  final int maxConexiones;

  /// Message burst allowance per connection.
  final int rafagaMensajes;

  /// Sustained messages per second per connection.
  final int mensajesPorSegundo;

  /// Enfriamiento de reconexión por IP tras desconexión por
  /// ABUSO (cola de salida llena, exceso de conexiones, rate
  /// limit sostenido): durante la espera el upgrade WS de esa
  /// IP se rechaza 429 con Retry-After. Una desconexión normal
  /// NO enfría: el cliente honesto reconecta al instante.
  /// Default 0 = desactivado (relay.example.toml muestra 5).
  ///
  /// Per-IP reconnect cooldown in seconds after a disconnect
  /// for ABUSE (full output queue, too many connections,
  /// sustained rate limit): during the wait that IP's
  /// WebSocket upgrade is rejected with 429 and Retry-After.
  /// A normal disconnect does NOT cool down: honest clients
  /// reconnect instantly. Default 0 = off.
  final int reconexionEsperaSegundos;

  // [publication] — publicación propia NIP-65/66 hacia afuera
  // (orden de Emanuel 2026-12-14). autoPush=false (default):
  // 65/66 de publicación propia APAGADOS, el relay no publica
  // nada afuera. true: firma su 10002/30166/10166 y los manda
  // a relaysPublicacion cada intervaloPublicacionSegundos.
  /// Self-publication switch (NIP-65/66): false (default)
  /// publishes nothing outside; true signs and sends the
  /// relay's own 10002/30166/10166 events.
  final bool autoPush;

  /// Seed relays the self-publication goes to.
  final List<String> relaysPublicacion;

  /// Seconds between self-publication rounds.
  final int intervaloPublicacionSegundos;

  /// URL pública efectiva: la de [server] url tal cual.
  /// Vacía o ausente = no configurada (null).
  ///
  /// The effective public URL: the configured server url
  /// as-is. Empty or absent means not configured (null).
  String? urlPublicaEfectiva(int puerto) {
    final explicita = urlPublica?.trim();
    return (explicita == null || explicita.isEmpty) ? null : explicita;
  }

  static const _mb = 1024 * 1024;

  /// Byte budget for the signature cache (half of the
  /// verification MB).
  int get bytesFirmas => cacheVerificacionMb * _mb ~/ 2;

  /// Byte budget for the delegation-token cache (a quarter
  /// of the verification MB).
  int get bytesTokens => cacheVerificacionMb * _mb ~/ 4;

  /// Byte budget for the pubkey-point cache (a quarter of
  /// the verification MB).
  int get bytesPuntos => cacheVerificacionMb * _mb ~/ 4;

  /// Byte budget for the group caches.
  int get bytesGrupos => cacheGruposMb * _mb;

  /// Byte budget for the count caches.
  int get bytesConteos => cacheConteosMb * _mb;

  /// Byte budget for the prepared-statement caches.
  int get bytesPreparadas => cachePreparadasMb * _mb;

  /// Output queue byte budget per connection.
  int get colaSalidaBytes => colaSalidaMb * _mb;

  /// SQLite page cache size in KiB.
  int get sqliteCacheKiB => cacheSqliteMb * 1024;

  /// Suma de presupuestos de cache compartidos (sin cola por
  /// conexión), para reportar el total al arrancar.
  ///
  /// Sum of the shared cache budgets in MB (without the
  /// per-connection queue), for reporting the total at
  /// startup.
  int get totalCacheMb =>
      cacheVerificacionMb +
      cacheGruposMb +
      cacheConteosMb +
      cachePreparadasMb +
      cacheSqliteMb;

  /// Returns a copy with the given fields replaced; fields
  /// left null keep their current value.
  ConfigRelay copiar({
    String? nombre,
    String? software,
    String? version,
    String? descripcion,
    String? iconoUrl,
    String? bannerUrl,
    String? contacto,
    String? urlPublica,
    Set<String>? admins,
    int? powMinimo,
    int? cacheVerificacionMb,
    int? cacheGruposMb,
    int? cacheConteosMb,
    int? cachePreparadasMb,
    int? colaSalidaMb,
    int? cacheSqliteMb,
    int? maxMensaje,
    int? maxSuscripciones,
    int? maxFiltros,
    int? maxValoresFiltro,
    int? maxLimit,
    int? maxTags,
    int? maxAutenticadosPorConexion,
    int? maxConexionesPorIp,
    int? maxConexiones,
    int? rafagaMensajes,
    int? mensajesPorSegundo,
    int? reconexionEsperaSegundos,
    bool? autoPush,
    List<String>? relaysPublicacion,
    int? intervaloPublicacionSegundos,
  }) =>
      ConfigRelay(
        nombre: nombre ?? this.nombre,
        software: software ?? this.software,
        version: version ?? this.version,
        descripcion: descripcion ?? this.descripcion,
        iconoUrl: iconoUrl ?? this.iconoUrl,
        bannerUrl: bannerUrl ?? this.bannerUrl,
        contacto: contacto ?? this.contacto,
        urlPublica: urlPublica ?? this.urlPublica,
        admins: admins ?? this.admins,
        powMinimo: powMinimo ?? this.powMinimo,
        cacheVerificacionMb: cacheVerificacionMb ?? this.cacheVerificacionMb,
        cacheGruposMb: cacheGruposMb ?? this.cacheGruposMb,
        cacheConteosMb: cacheConteosMb ?? this.cacheConteosMb,
        cachePreparadasMb: cachePreparadasMb ?? this.cachePreparadasMb,
        colaSalidaMb: colaSalidaMb ?? this.colaSalidaMb,
        cacheSqliteMb: cacheSqliteMb ?? this.cacheSqliteMb,
        maxMensaje: maxMensaje ?? this.maxMensaje,
        maxSuscripciones: maxSuscripciones ?? this.maxSuscripciones,
        maxFiltros: maxFiltros ?? this.maxFiltros,
        maxValoresFiltro: maxValoresFiltro ?? this.maxValoresFiltro,
        maxLimit: maxLimit ?? this.maxLimit,
        maxTags: maxTags ?? this.maxTags,
        maxAutenticadosPorConexion:
            maxAutenticadosPorConexion ?? this.maxAutenticadosPorConexion,
        maxConexionesPorIp: maxConexionesPorIp ?? this.maxConexionesPorIp,
        maxConexiones: maxConexiones ?? this.maxConexiones,
        rafagaMensajes: rafagaMensajes ?? this.rafagaMensajes,
        mensajesPorSegundo: mensajesPorSegundo ?? this.mensajesPorSegundo,
        reconexionEsperaSegundos:
            reconexionEsperaSegundos ?? this.reconexionEsperaSegundos,
        autoPush: autoPush ?? this.autoPush,
        relaysPublicacion: relaysPublicacion ?? this.relaysPublicacion,
        intervaloPublicacionSegundos:
            intervaloPublicacionSegundos ?? this.intervaloPublicacionSegundos,
      );

  /// Config del proceso (archivo + entorno), cargada una vez.
  /// La usan los caches estáticos por isolate (firmas, tokens,
  /// puntos); el resto recibe la config por constructor.
  ///
  /// The process configuration (file plus environment),
  /// loaded once. The per-isolate static caches (signatures,
  /// tokens, points) use it; everything else receives the
  /// config through its constructor.
  static final actual = cargar().$1;

  /// Carga relay.toml y aplica el entorno encima. Ruta:
  /// explícita > RELAY_CONFIG > ./relay.toml > junto al
  /// ejecutable > carpeta padre del ejecutable (layout
  /// bin/ + raíz del zip Windows; ver ruta_config.dart).
  /// Devuelve la config y los avisos (archivo inválido, claves
  /// desconocidas, valores fuera de rango): nunca tira.
  ///
  /// Loads relay.toml and applies the environment on top.
  /// Path resolution: explicit, then RELAY_CONFIG, then
  /// ./relay.toml, then next to the executable, then the
  /// executable's parent folder. Returns the config and the
  /// warnings (invalid file, unknown keys, out-of-range
  /// values); it never throws.
  static (ConfigRelay, List<String>) cargar(
      {String? ruta, Map<String, String>? entorno}) {
    final env = entorno ?? Platform.environment;
    final avisos = <String>[];
    var config = const ConfigRelay();
    final camino = resolverRutaConfig(
      rutaExplicita: ruta,
      entorno: env,
      directorioActual: Directory.current.path,
      rutaEjecutable: Platform.resolvedExecutable,
      existe: (r) => File(r).existsSync(),
    );
    final archivo = File(camino);
    if (archivo.existsSync()) {
      try {
        final tabla = parsearToml(archivo.readAsStringSync());
        config = _desdeTabla(_normalizarTabla(tabla), avisos);
      } on FormatException catch (e) {
        avisos.add('$camino is invalid (${e.message}); using defaults');
      } catch (e) {
        avisos.add('could not read $camino ($e); using defaults');
      }
    } else if (ruta != null || (env['RELAY_CONFIG'] ?? '').isNotEmpty) {
      avisos.add('$camino does not exist; using defaults');
    }
    config = _desdeEntorno(config, env, avisos);
    return (config, avisos);
  }

  /// Spanish keys from ndart 0.0.1 are accepted as aliases so
  /// an existing relay.toml keeps working. English wins when
  /// both spellings of a key (or section) are present.
  static Map<String, Map<String, Object?>> _normalizarTabla(
      Map<String, Map<String, Object?>> tabla) {
    const secciones = {
      'servidor': 'server',
      'limites': 'limits',
      'publicacion': 'publication',
    };
    const claves = {
      'server': {
        'nombre': 'name',
        'descripcion': 'description',
        'icono_url': 'icon_url',
        'contacto': 'contact',
        'pow_minimo': 'min_pow',
      },
      'cache': {
        'verificacion_mb': 'verification_mb',
        'grupos_mb': 'groups_mb',
        'conteos_mb': 'counts_mb',
        'preparadas_mb': 'prepared_mb',
        'cola_salida_mb': 'output_queue_mb',
      },
      'limits': {
        'max_mensaje': 'max_message',
        'max_suscripciones': 'max_subscriptions',
        'max_filtros': 'max_filters',
        'max_valores_filtro': 'max_filter_values',
        'max_autenticados_por_conexion': 'max_authenticated_per_connection',
        'max_conexiones_por_ip': 'max_connections_per_ip',
        'max_conexiones': 'max_connections',
        'rafaga_mensajes': 'message_burst',
        'mensajes_por_segundo': 'messages_per_second',
        'reconexion_espera_segundos': 'reconnect_wait_seconds',
      },
      'publication': {
        'intervalo_segundos': 'interval_seconds',
      },
    };
    final salida = <String, Map<String, Object?>>{};
    // Aliases first, English last so English wins.
    for (final soloAlias in [true, false]) {
      tabla.forEach((seccion, valores) {
        final esAlias = secciones.containsKey(seccion);
        if (esAlias != soloAlias) return;
        final destino = secciones[seccion] ?? seccion;
        final mapa = salida.putIfAbsent(destino, () => {});
        valores.forEach((clave, valor) {
          final claveDestino = claves[destino]?[clave] ?? clave;
          if (soloAlias || claveDestino == clave) {
            mapa[claveDestino] = valor;
          } else if (!mapa.containsKey(claveDestino)) {
            mapa[claveDestino] = valor;
          }
        });
      });
    }
    return salida;
  }

  static ConfigRelay _desdeTabla(
      Map<String, Map<String, Object?>> tabla, List<String> avisos) {
    var c = const ConfigRelay();
    int entero(String seccion, String clave, int actual,
        {int min = 0, int? max}) {
      final v = tabla[seccion]?[clave];
      if (v == null) return actual;
      if (v is! int || v < min || (max != null && v > max)) {
        avisos.add('[$seccion] $clave=$v is invalid (integer '
            '${max == null ? '>= $min' : 'entre $min y $max'}); '
            'using $actual');
        return actual;
      }
      return v;
    }

    String texto(String seccion, String clave, String actual) {
      final v = tabla[seccion]?[clave];
      if (v == null) return actual;
      if (v is! String || v.isEmpty) {
        avisos.add(
            '[$seccion] $clave is invalid (non-empty text); using $actual');
        return actual;
      }
      return v;
    }

    String? urlHttp(String clave) {
      final v = tabla['server']?[clave];
      // Vacía = no configurada (así viene en el ejemplo):
      // silencio, sin aviso.
      if (v == null || (v is String && v.trim().isEmpty)) return null;
      final uri = v is String ? Uri.tryParse(v) : null;
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        avisos.add('[server] $clave="$v" is not an http(s) URL; ignoring it');
        return null;
      }
      return v as String;
    }

    bool booleano(String seccion, String clave, bool actual) {
      final v = tabla[seccion]?[clave];
      if (v == null) return actual;
      if (v is! bool) {
        avisos.add('[$seccion] $clave=$v is invalid (true/false); '
            'using $actual');
        return actual;
      }
      return v;
    }

    String? textoOpcional(String seccion, String clave) {
      final v = tabla[seccion]?[clave];
      if (v == null || (v is String && v.isEmpty)) return null;
      if (v is! String) {
        avisos.add('[$seccion] $clave is invalid (text); ignoring it');
        return null;
      }
      return v;
    }

    List<String> relaysSemilla() {
      final v = tabla['publication']?['relays'];
      if (v == null) return c.relaysPublicacion;
      if (v is! List) {
        avisos.add('[publication] relays is invalid (list of '
            'strings); ignoring it');
        return c.relaysPublicacion;
      }
      final sanos = <String>[];
      for (final r in v.whereType<String>()) {
        final uri = Uri.tryParse(r);
        if (uri != null &&
            (uri.scheme == 'ws' || uri.scheme == 'wss') &&
            uri.host.isNotEmpty) {
          if (!sanos.contains(r)) sanos.add(r);
        } else {
          avisos.add('[publication] seed relay "$r" is not a ws(s) URL; '
              'ignoring it');
        }
      }
      return sanos;
    }

    final adminsCrudos = tabla['server']?['admins'];
    c = c.copiar(
      nombre: texto('server', 'name', c.nombre),
      software: texto('server', 'software', c.software),
      version: texto('server', 'version', c.version),
      descripcion: texto('server', 'description', c.descripcion),
      iconoUrl: urlHttp('icon_url'),
      bannerUrl: urlHttp('banner_url'),
      contacto: tabla['server']?['contact'] is String
          ? tabla['server']!['contact'] as String
          : c.contacto,
      // url vacía = no configurada.
      urlPublica: textoOpcional('server', 'url') ?? c.urlPublica,
      admins: adminsCrudos is List
          ? adminsCrudos.whereType<String>().toSet()
          : c.admins,
      powMinimo: entero('server', 'min_pow', c.powMinimo),
      cacheVerificacionMb:
          entero('cache', 'verification_mb', c.cacheVerificacionMb, min: 1),
      cacheGruposMb: entero('cache', 'groups_mb', c.cacheGruposMb, min: 1),
      cacheConteosMb: entero('cache', 'counts_mb', c.cacheConteosMb, min: 1),
      cachePreparadasMb:
          entero('cache', 'prepared_mb', c.cachePreparadasMb, min: 1),
      colaSalidaMb: entero('cache', 'output_queue_mb', c.colaSalidaMb, min: 1),
      cacheSqliteMb: entero('cache', 'sqlite_mb', c.cacheSqliteMb, min: 1),
      maxMensaje: entero('limits', 'max_message', c.maxMensaje, min: 1024),
      maxSuscripciones:
          entero('limits', 'max_subscriptions', c.maxSuscripciones, min: 1),
      maxFiltros: entero('limits', 'max_filters', c.maxFiltros, min: 1),
      maxValoresFiltro:
          entero('limits', 'max_filter_values', c.maxValoresFiltro, min: 1),
      maxLimit: entero('limits', 'max_limit', c.maxLimit, min: 1),
      maxTags: entero('limits', 'max_tags', c.maxTags, min: 1),
      maxAutenticadosPorConexion: entero('limits',
          'max_authenticated_per_connection', c.maxAutenticadosPorConexion,
          min: 1),
      maxConexionesPorIp: entero(
          'limits', 'max_connections_per_ip', c.maxConexionesPorIp,
          min: 1),
      maxConexiones:
          entero('limits', 'max_connections', c.maxConexiones, min: 1),
      rafagaMensajes:
          entero('limits', 'message_burst', c.rafagaMensajes, min: 1),
      mensajesPorSegundo:
          entero('limits', 'messages_per_second', c.mensajesPorSegundo, min: 1),
      reconexionEsperaSegundos: entero(
          'limits', 'reconnect_wait_seconds', c.reconexionEsperaSegundos),
      autoPush: booleano('publication', 'auto_push', c.autoPush),
      relaysPublicacion: relaysSemilla(),
      intervaloPublicacionSegundos: entero(
          'publication', 'interval_seconds', c.intervaloPublicacionSegundos,
          min: 1),
    );
    const conocidas = {
      'server': {
        'name',
        'software',
        'version',
        'description',
        'icon_url',
        'banner_url',
        'contact',
        'url',
        'admins',
        'min_pow'
      },
      'cache': {
        'verification_mb',
        'groups_mb',
        'counts_mb',
        'prepared_mb',
        'output_queue_mb',
        'sqlite_mb'
      },
      'limits': {
        'max_message',
        'max_subscriptions',
        'max_filters',
        'max_filter_values',
        'max_limit',
        'max_tags',
        'max_authenticated_per_connection',
        'max_connections_per_ip',
        'max_connections',
        'message_burst',
        'messages_per_second',
        'reconnect_wait_seconds'
      },
      'publication': {'auto_push', 'relays', 'interval_seconds'},
    };
    // Sections owned by an embedding layer (xlbit's [cli]
    // and [red]) are not the engine's business: ignore them
    // silently instead of warning on every startup.
    const ajenas = {'cli', 'red'};
    tabla.forEach((seccion, claves) {
      if (ajenas.contains(seccion)) return;
      for (final clave in claves.keys) {
        if (!(conocidas[seccion]?.contains(clave) ?? false)) {
          avisos.add('[$seccion] $clave is unknown; ignoring it');
        }
      }
    });
    return c;
  }

  /// El entorno pisa al TOML (las variables de siempre) y
  /// RELAY_RAM_MB queda como atajo: reparte ese total entre los
  /// caches en la proporción de los defaults.
  static ConfigRelay _desdeEntorno(
      ConfigRelay c, Map<String, String> env, List<String> avisos) {
    final ramMb = int.tryParse(env['RELAY_RAM_MB'] ?? '');
    if (env.containsKey('RELAY_RAM_MB') && ramMb == null) {
      avisos.add('RELAY_RAM_MB="${env['RELAY_RAM_MB']}" no es un entero; '
          'ignoring it');
    }
    if (ramMb != null) {
      final total = ramMb.clamp(16, 65536);
      const base = ConfigRelay();
      int parte(int mb) =>
          (total * mb / base.totalCacheMb).round().clamp(1, 65536);
      c = c.copiar(
        cacheVerificacionMb: parte(base.cacheVerificacionMb),
        cacheGruposMb: parte(base.cacheGruposMb),
        cacheConteosMb: parte(base.cacheConteosMb),
        cachePreparadasMb: parte(base.cachePreparadasMb),
        cacheSqliteMb: parte(base.cacheSqliteMb),
        colaSalidaMb: (total / 32).round().clamp(1, 64),
      );
    }
    int? enteroEnv(String clave) {
      final crudo = env[clave];
      if (crudo == null) return null;
      final v = int.tryParse(crudo);
      if (v == null) {
        avisos.add('$clave="$crudo" is not an integer; ignoring it');
      }
      return v;
    }

    final colaBytes = enteroEnv('RELAY_COLA_SALIDA_BYTES');
    final autoPushEnv = switch (env['RELAY_AUTO_PUSH']) {
      null => null,
      'true' || '1' => true,
      'false' || '0' => false,
      final otro => () {
          avisos.add('RELAY_AUTO_PUSH="$otro" is not true/false; '
              'ignoring it');
          return null;
        }(),
    };
    return c.copiar(
      urlPublica: env['RELAY_URL'] ?? c.urlPublica,
      admins: env.containsKey('RELAY_ADMINS')
          ? env['RELAY_ADMINS']!.split(',').where((a) => a.isNotEmpty).toSet()
          : c.admins,
      powMinimo: enteroEnv('RELAY_MIN_POW') ?? c.powMinimo,
      colaSalidaMb: colaBytes == null
          ? c.colaSalidaMb
          : (colaBytes / _mb).ceil().clamp(1, 65536),
      autoPush: autoPushEnv ?? c.autoPush,
      relaysPublicacion: env.containsKey('RELAY_PUBLICACION_RELAYS')
          ? env['RELAY_PUBLICACION_RELAYS']!
              .split(',')
              .where((r) => r.isNotEmpty)
              .toList()
          : c.relaysPublicacion,
      intervaloPublicacionSegundos: enteroEnv('RELAY_PUBLICACION_INTERVALO') ??
          c.intervaloPublicacionSegundos,
    );
  }
}

/// Parser TOML chico para el subconjunto de relay.toml:
/// secciones `[nombre]`, `clave = valor` con enteros, booleanos,
/// strings "..." o '...' y listas de strings ["a", "b"];
/// comentarios `#` fuera de string. Lo demás es FormatException
/// con número de línea.
///
/// Small TOML parser for the relay.toml subset: sections,
/// `key = value` with integers, booleans, double- or
/// single-quoted strings and string lists; `#` comments
/// outside strings. Anything else is a FormatException
/// carrying the line number.
Map<String, Map<String, Object?>> parsearToml(String texto) {
  final tabla = <String, Map<String, Object?>>{};
  var seccion = '';
  final lineas = texto.split('\n');
  for (var i = 0; i < lineas.length; i++) {
    final linea = _sinComentario(lineas[i]).trim();
    if (linea.isEmpty) continue;
    if (linea.startsWith('[') && linea.endsWith(']')) {
      seccion = linea.substring(1, linea.length - 1).trim();
      if (seccion.isEmpty) {
        throw FormatException('línea ${i + 1}: sección vacía');
      }
      tabla.putIfAbsent(seccion, () => {});
      continue;
    }
    final igual = linea.indexOf('=');
    if (igual <= 0) {
      throw FormatException('línea ${i + 1}: esperaba clave = valor');
    }
    final clave = linea.substring(0, igual).trim();
    final crudo = linea.substring(igual + 1).trim();
    tabla.putIfAbsent(seccion, () => {})[clave] = _valorToml(crudo, i + 1);
  }
  return tabla;
}

String _sinComentario(String linea) {
  var enString = false;
  var comilla = '';
  for (var i = 0; i < linea.length; i++) {
    final ch = linea[i];
    if (enString) {
      if (ch == comilla && (i == 0 || linea[i - 1] != '\\')) enString = false;
    } else if (ch == '"' || ch == "'") {
      enString = true;
      comilla = ch;
    } else if (ch == '#') {
      return linea.substring(0, i);
    }
  }
  return linea;
}

Object? _valorToml(String crudo, int linea) {
  if (crudo == 'true') return true;
  if (crudo == 'false') return false;
  final entero = int.tryParse(crudo.replaceAll('_', ''));
  if (entero != null) return entero;
  if (crudo.length >= 2 &&
      ((crudo.startsWith('"') && crudo.endsWith('"')) ||
          (crudo.startsWith("'") && crudo.endsWith("'")))) {
    return crudo.substring(1, crudo.length - 1);
  }
  if (crudo.startsWith('[') && crudo.endsWith(']')) {
    final dentro = crudo.substring(1, crudo.length - 1).trim();
    if (dentro.isEmpty) return <String>[];
    return [
      for (final parte in dentro.split(','))
        if (parte.trim().isNotEmpty)
          switch (_valorToml(parte.trim(), linea)) {
            final String s => s,
            _ => throw FormatException(
                'línea $linea: la lista solo admite strings'),
          },
    ];
  }
  throw FormatException('línea $linea: valor no soportado: $crudo');
}
