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
/// defaults, nunca crash. Ejemplo completo: relay.ejemplo.toml.
library;

import 'dart:io';

import 'ruta_config.dart';

/// Configuración efectiva del relay. Los defaults de cache
/// suman ~464 MB (sin contar la cola de salida, que es por
/// conexión): bajar todo a ~128 MB o subir a GB es editar los
/// números de [cache] en relay.toml, cada cache con su MB.
class ConfigRelay {
  const ConfigRelay({
    this.nombre = 'ndart',
    this.software = 'spacebit',
    this.version = '0.0.1',
    this.descripcion = 'Relay Nostr en Dart + SQLite',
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

  // [servidor] — identidad declarada en NIP-11. El nombre es el
  // valor inicial: NIP-86 changerelayname lo pisa en runtime
  // mientras el relay corre (gestion.info('name') manda).
  final String nombre;
  final String software;
  final String version;
  final String descripcion;

  /// URL de perfil del relay (NIP-11 `icon`), banner y contacto
  /// (NIP-11 `banner`/`contact`): se declaran solo si están
  /// configurados. NIP-86 changeicon/changedescription en
  /// runtime pisan estos valores mientras el relay corre.
  final String? iconoUrl;
  final String? bannerUrl;
  final String? contacto;
  final String? urlPublica;
  final Set<String> admins;
  final int powMinimo;

  // [cache] — MB por tipo, desalojo LRU por bytes estimados
  // (cache_lru.dart). Verificación reparte su MB entre firmas
  // (1/2), tokens de delegación (1/4) y puntos de pubkey por
  // isolate (1/4): son tres caches del mismo tipo.
  final int cacheVerificacionMb;
  final int cacheGruposMb;
  final int cacheConteosMb;
  final int cachePreparadasMb;

  /// Cola de salida por conexión (no es cache compartido: cada
  /// conexión lenta retiene hasta esto).
  final int colaSalidaMb;

  /// Cache de páginas de SQLite (PRAGMA cache_size).
  final int cacheSqliteMb;

  // [limites]
  final int maxMensaje;
  final int maxSuscripciones;
  final int maxFiltros;
  final int maxValoresFiltro;
  final int maxLimit;
  final int maxTags;
  final int maxAutenticadosPorConexion;
  final int maxConexionesPorIp;
  final int maxConexiones;
  final int rafagaMensajes;
  final int mensajesPorSegundo;

  /// Enfriamiento de reconexión por IP tras desconexión por
  /// ABUSO (cola de salida llena, exceso de conexiones, rate
  /// limit sostenido): durante la espera el upgrade WS de esa
  /// IP se rechaza 429 con Retry-After. Una desconexión normal
  /// NO enfría: el cliente honesto reconecta al instante.
  /// Default 0 = desactivado (relay.ejemplo.toml muestra 5).
  final int reconexionEsperaSegundos;

  // [publicacion] — publicación propia NIP-65/66 hacia afuera
  // (orden de Emanuel 2026-12-14). autoPush=false (default):
  // 65/66 de publicación propia APAGADOS, el relay no publica
  // nada afuera. true: firma su 10002/30166/10166 y los manda
  // a relaysPublicacion cada intervaloPublicacionSegundos.
  final bool autoPush;
  final List<String> relaysPublicacion;
  final int intervaloPublicacionSegundos;

  /// URL pública efectiva: la de [servidor] url tal cual.
  /// Vacía o ausente = no configurada (null).
  String? urlPublicaEfectiva(int puerto) {
    final explicita = urlPublica?.trim();
    return (explicita == null || explicita.isEmpty) ? null : explicita;
  }

  static const _mb = 1024 * 1024;
  int get bytesFirmas => cacheVerificacionMb * _mb ~/ 2;
  int get bytesTokens => cacheVerificacionMb * _mb ~/ 4;
  int get bytesPuntos => cacheVerificacionMb * _mb ~/ 4;
  int get bytesGrupos => cacheGruposMb * _mb;
  int get bytesConteos => cacheConteosMb * _mb;
  int get bytesPreparadas => cachePreparadasMb * _mb;
  int get colaSalidaBytes => colaSalidaMb * _mb;
  int get sqliteCacheKiB => cacheSqliteMb * 1024;

  /// Suma de presupuestos de cache compartidos (sin cola por
  /// conexión), para reportar el total al arrancar.
  int get totalCacheMb => cacheVerificacionMb +
      cacheGruposMb +
      cacheConteosMb +
      cachePreparadasMb +
      cacheSqliteMb;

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
        intervaloPublicacionSegundos: intervaloPublicacionSegundos ??
            this.intervaloPublicacionSegundos,
      );

  /// Config del proceso (archivo + entorno), cargada una vez.
  /// La usan los caches estáticos por isolate (firmas, tokens,
  /// puntos); el resto recibe la config por constructor.
  static final actual = cargar().$1;

  /// Carga relay.toml y aplica el entorno encima. Ruta:
  /// explícita > RELAY_CONFIG > ./relay.toml > junto al
  /// ejecutable > carpeta padre del ejecutable (layout
  /// bin/ + raíz del zip Windows; ver ruta_config.dart).
  /// Devuelve la config y los avisos (archivo inválido, claves
  /// desconocidas, valores fuera de rango): nunca tira.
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
        config = _desdeTabla(tabla, avisos);
      } on FormatException catch (e) {
        avisos.add('$camino inválido (${e.message}); uso defaults');
      } catch (e) {
        avisos.add('no pude leer $camino ($e); uso defaults');
      }
    } else if (ruta != null || (env['RELAY_CONFIG'] ?? '').isNotEmpty) {
      avisos.add('$camino no existe; uso defaults');
    }
    config = _desdeEntorno(config, env, avisos);
    return (config, avisos);
  }

  static ConfigRelay _desdeTabla(
      Map<String, Map<String, Object?>> tabla, List<String> avisos) {
    var c = const ConfigRelay();
    int entero(String seccion, String clave, int actual,
        {int min = 0, int? max}) {
      final v = tabla[seccion]?[clave];
      if (v == null) return actual;
      if (v is! int || v < min || (max != null && v > max)) {
        avisos.add('[$seccion] $clave=$v inválido (entero '
            '${max == null ? '>= $min' : 'entre $min y $max'}); '
            'uso $actual');
        return actual;
      }
      return v;
    }

    String texto(String seccion, String clave, String actual) {
      final v = tabla[seccion]?[clave];
      if (v == null) return actual;
      if (v is! String || v.isEmpty) {
        avisos.add('[$seccion] $clave inválido (texto no vacío); uso $actual');
        return actual;
      }
      return v;
    }

    String? urlHttp(String clave) {
      final v = tabla['servidor']?[clave];
      // Vacía = no configurada (así viene en el ejemplo):
      // silencio, sin aviso.
      if (v == null || (v is String && v.trim().isEmpty)) return null;
      final uri = v is String ? Uri.tryParse(v) : null;
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        avisos.add('[servidor] $clave="$v" no es URL http(s); la ignoro');
        return null;
      }
      return v as String;
    }

    bool booleano(String seccion, String clave, bool actual) {
      final v = tabla[seccion]?[clave];
      if (v == null) return actual;
      if (v is! bool) {
        avisos.add('[$seccion] $clave=$v inválido (true/false); '
            'uso $actual');
        return actual;
      }
      return v;
    }

    String? textoOpcional(String seccion, String clave) {
      final v = tabla[seccion]?[clave];
      if (v == null || (v is String && v.isEmpty)) return null;
      if (v is! String) {
        avisos.add('[$seccion] $clave inválido (texto); lo ignoro');
        return null;
      }
      return v;
    }

    List<String> relaysSemilla() {
      final v = tabla['publicacion']?['relays'];
      if (v == null) return c.relaysPublicacion;
      if (v is! List) {
        avisos.add('[publicacion] relays inválido (lista de '
            'strings); lo ignoro');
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
          avisos.add('[publicacion] relay semilla "$r" no es URL '
              'ws(s); lo ignoro');
        }
      }
      return sanos;
    }

    final adminsCrudos = tabla['servidor']?['admins'];
    c = c.copiar(
      nombre: texto('servidor', 'nombre', c.nombre),
      software: texto('servidor', 'software', c.software),
      version: texto('servidor', 'version', c.version),
      descripcion: texto('servidor', 'descripcion', c.descripcion),
      iconoUrl: urlHttp('icono_url'),
      bannerUrl: urlHttp('banner_url'),
      contacto: tabla['servidor']?['contacto'] is String
          ? tabla['servidor']!['contacto'] as String
          : c.contacto,
      // url vacía = no configurada.
      urlPublica: textoOpcional('servidor', 'url') ?? c.urlPublica,
      admins: adminsCrudos is List
          ? adminsCrudos.whereType<String>().toSet()
          : c.admins,
      powMinimo: entero('servidor', 'pow_minimo', c.powMinimo),
      cacheVerificacionMb:
          entero('cache', 'verificacion_mb', c.cacheVerificacionMb, min: 1),
      cacheGruposMb: entero('cache', 'grupos_mb', c.cacheGruposMb, min: 1),
      cacheConteosMb: entero('cache', 'conteos_mb', c.cacheConteosMb, min: 1),
      cachePreparadasMb:
          entero('cache', 'preparadas_mb', c.cachePreparadasMb, min: 1),
      colaSalidaMb: entero('cache', 'cola_salida_mb', c.colaSalidaMb, min: 1),
      cacheSqliteMb: entero('cache', 'sqlite_mb', c.cacheSqliteMb, min: 1),
      maxMensaje: entero('limites', 'max_mensaje', c.maxMensaje, min: 1024),
      maxSuscripciones:
          entero('limites', 'max_suscripciones', c.maxSuscripciones, min: 1),
      maxFiltros: entero('limites', 'max_filtros', c.maxFiltros, min: 1),
      maxValoresFiltro:
          entero('limites', 'max_valores_filtro', c.maxValoresFiltro, min: 1),
      maxLimit: entero('limites', 'max_limit', c.maxLimit, min: 1),
      maxTags: entero('limites', 'max_tags', c.maxTags, min: 1),
      maxAutenticadosPorConexion: entero('limites',
          'max_autenticados_por_conexion', c.maxAutenticadosPorConexion,
          min: 1),
      maxConexionesPorIp:
          entero('limites', 'max_conexiones_por_ip', c.maxConexionesPorIp,
              min: 1),
      maxConexiones:
          entero('limites', 'max_conexiones', c.maxConexiones, min: 1),
      rafagaMensajes:
          entero('limites', 'rafaga_mensajes', c.rafagaMensajes, min: 1),
      mensajesPorSegundo: entero(
          'limites', 'mensajes_por_segundo', c.mensajesPorSegundo,
          min: 1),
      reconexionEsperaSegundos: entero('limites',
          'reconexion_espera_segundos', c.reconexionEsperaSegundos),
      autoPush: booleano('publicacion', 'auto_push', c.autoPush),
      relaysPublicacion: relaysSemilla(),
      intervaloPublicacionSegundos: entero('publicacion',
          'intervalo_segundos', c.intervaloPublicacionSegundos,
          min: 1),
    );
    const conocidas = {
      'servidor': {
        'nombre', 'software', 'version', 'descripcion', 'icono_url',
        'banner_url', 'contacto', 'url', 'admins', 'pow_minimo'
      },
      'cache': {
        'verificacion_mb', 'grupos_mb', 'conteos_mb', 'preparadas_mb',
        'cola_salida_mb', 'sqlite_mb'
      },
      'limites': {
        'max_mensaje', 'max_suscripciones', 'max_filtros',
        'max_valores_filtro', 'max_limit', 'max_tags',
        'max_autenticados_por_conexion', 'max_conexiones_por_ip',
        'max_conexiones', 'rafaga_mensajes', 'mensajes_por_segundo',
        'reconexion_espera_segundos'
      },
      'publicacion': {'auto_push', 'relays', 'intervalo_segundos'},
    };
    tabla.forEach((seccion, claves) {
      for (final clave in claves.keys) {
        if (!(conocidas[seccion]?.contains(clave) ?? false)) {
          avisos.add('[$seccion] $clave desconocida; la ignoro');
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
          'lo ignoro');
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
      if (v == null) avisos.add('$clave="$crudo" no es un entero; lo ignoro');
      return v;
    }

    final colaBytes = enteroEnv('RELAY_COLA_SALIDA_BYTES');
    final autoPushEnv = switch (env['RELAY_AUTO_PUSH']) {
      null => null,
      'true' || '1' => true,
      'false' || '0' => false,
      final otro => () {
          avisos.add('RELAY_AUTO_PUSH="$otro" no es true/false; '
              'lo ignoro');
          return null;
        }(),
    };
    return c.copiar(
      urlPublica: env['RELAY_URL'] ?? c.urlPublica,
      admins: env.containsKey('RELAY_ADMINS')
          ? env['RELAY_ADMINS']!
              .split(',')
              .where((a) => a.isNotEmpty)
              .toSet()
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
      intervaloPublicacionSegundos:
          enteroEnv('RELAY_PUBLICACION_INTERVALO') ??
              c.intervaloPublicacionSegundos,
    );
  }
}

/// Parser TOML chico para el subconjunto de relay.toml:
/// secciones `[nombre]`, `clave = valor` con enteros, booleanos,
/// strings "..." o '...' y listas de strings ["a", "b"];
/// comentarios `#` fuera de string. Lo demás es FormatException
/// con número de línea.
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
