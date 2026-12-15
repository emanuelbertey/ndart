/// Estado compartido del relay: clientes y sus suscripciones.
///
/// Shared relay state: connected clients and their
/// subscriptions, plus the per-connection limits and queues.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'almacen_sqlite.dart';
import 'cache_grupos.dart';
import 'cola_salida.dart';
import 'conexion_ws.dart';
import 'evento.dart';
import 'gestion.dart';
import 'hex.dart';
import 'identidad.dart';
import 'filtro.dart';
import 'limites.dart';
import 'pool_verificacion.dart';
import 'cache_lru.dart';
import 'config_relay.dart';

/// Una suscripción viva: conexión, subId y sus filtros. Es la
/// referencia que guardan los índices por id/kind/autor/tag de [Sesion].
///
/// A live subscription: connection, subId and its filters.
/// This is the reference kept by the id/kind/author/tag
/// indexes of [Sesion].
typedef Suscripcion = ({ConexionWs ws, String subId, List<Filtro> filtros});

/// The shared state of one relay instance.
///
/// Holds every live connection and subscription, the
/// subscription indexes used for live broadcast, the
/// ordered EVENT processing chain, AUTH challenges, rate
/// limits and the bounded outbound queues. Handlers read
/// and update it; it does not parse wire messages itself.
class Sesion {
  /// Creates the session state over [almacen].
  ///
  /// Optional values default to the effective [ConfigRelay]
  /// (relay.toml plus environment); explicit arguments win,
  /// which is how tests shrink limits without flooding.
  Sesion(this.almacen,
      {this.identidad,
      Set<String>? admins,
      String? urlPublica,
      int? dificultadMinimaPow,
      int? topeConexionesPorIp,
      int? topeConexiones,
      int? trabajadoresVerificacion,
      int colaVerificacion = maxColaVerificacion,
      ConfigRelay? config,
      int? topeColaSalida,
      this.rafagaHttp = rafagaHttpPorIp,
      this.httpPorSegundo = httpPorIpPorSegundo,
      this.rafagaUpgrade = rafagaUpgradePorIp,
      this.upgradePorSegundo = upgradesPorIpPorSegundo,
      this.topeClaimsPendientes = maxClaimsPendientes,
      this.topeRegistrosNeg = maxRegistrosNegPorConexion,
      this.topeCadenaEventos = maxCadenaEventos})
      : config = config ?? ConfigRelay.actual,
        admins = admins ?? (config ?? ConfigRelay.actual).admins,
        urlPublica = urlPublica ?? (config ?? ConfigRelay.actual).urlPublica,
        dificultadMinimaPow =
            dificultadMinimaPow ?? (config ?? ConfigRelay.actual).powMinimo,
        topeConexionesPorIp = topeConexionesPorIp ??
            (config ?? ConfigRelay.actual).maxConexionesPorIp,
        topeConexiones =
            topeConexiones ?? (config ?? ConfigRelay.actual).maxConexiones,
        topeColaSalida =
            topeColaSalida ?? (config ?? ConfigRelay.actual).colaSalidaBytes,
        cacheGruposGlobal =
            cacheGruposDe(almacen, config ?? ConfigRelay.actual),
        gestion = Gestion(almacen.db),
        poolVerificacion = PoolVerificacion(
            trabajadores: trabajadoresVerificacion, colaMax: colaVerificacion);

  /// The SQLite event store behind this relay.
  /// The NIP-86/43/62 management state kept in SQLite.
  final AlmacenSqlite almacen;
  final Gestion gestion;

  /// Configuración efectiva (relay.toml + entorno): identidad
  /// NIP-11, MB por cache y límites (config_relay.dart).
  ///
  /// The effective configuration (relay.toml plus
  /// environment): NIP-11 identity, per-cache MB budgets
  /// and limits (see config_relay.dart).
  final ConfigRelay config;

  /// Pool de isolates que verifica firmas Schnorr en paralelo;
  /// el hilo principal atiende WS, SQLite y difusión.
  ///
  /// Isolate pool verifying Schnorr signatures in parallel;
  /// the main thread serves WebSocket, SQLite and broadcast.
  final PoolVerificacion poolVerificacion;

  /// Cadena de procesamiento de EVENT ya verificados, en orden
  /// de llegada: las firmas se verifican en paralelo, pero
  /// guardar/difundir/responder OK va en el orden en que cada
  /// evento entró, igual que cuando todo era sincrónico. Así
  /// un kind 5 nunca se adelanta al evento que borra, un
  /// reemplazable viejo no pisa al nuevo por terminar antes de
  /// verificar, y el duplicado se detecta contra el primero.
  /// La cadena no crece sin límite: la vía normal entra por el
  /// pool (cola acotada) y el duplicado exacto, que lo saltea,
  /// queda acotado por [topeCadenaEventos] (ver limites.dart).
  Future<void> _cadenaEventos = Future<void>.value();
  var _enCadenaEventos = 0;

  /// Techo de trabajos en la cadena; configurable para
  /// testearlo sin inundar 1.024 eventos.
  ///
  /// Cap on jobs in the EVENT chain; configurable so tests
  /// need not flood 1,024 events.
  final int topeCadenaEventos;

  /// Trabajos en la cadena ahora (esperando + en curso).
  ///
  /// Jobs in the EVENT chain right now (waiting plus running).
  int get enCadenaEventos => _enCadenaEventos;

  /// true si [tarea] entró a la cadena; false si está llena y
  /// el llamador debe rechazar con `rate-limited` sin guardar.
  /// Un duplicado exacto ([esDuplicado]) solo puede ocupar la
  /// mitad de la cadena: la otra mitad queda reservada a
  /// eventos nuevos, así la inundación de duplicados no deja
  /// al honesto esperando detrás de todo el atraso ni
  /// rechazado por una cadena llena de re-publicaciones.
  ///
  /// True if the job entered the chain; false if it is full
  /// and the caller must reject with `rate-limited` without
  /// storing. An exact duplicate may only take half the
  /// chain, so a duplicate flood cannot starve new events.
  bool encadenarEvento(Future<void> Function() tarea,
      {bool esDuplicado = false}) {
    final tope = esDuplicado ? topeCadenaEventos ~/ 2 : topeCadenaEventos;
    if (_enCadenaEventos >= tope) return false;
    _enCadenaEventos++;
    _cadenaEventos = _cadenaEventos
        .then((_) => tarea())
        .catchError((Object e, StackTrace s) =>
            stderr.writeln('error procesando EVENT: $e\n$s'))
        .whenComplete(() => _enCadenaEventos--);
    return true;
  }

  /// Identidad del relay (firma NIP-43) y admins NIP-86 extra.
  ///
  /// Relay identity (signs NIP-43) and extra NIP-86 admins.
  final IdentidadRelay? identidad;
  final Set<String> admins;

  /// URL pública del relay (ws://...), para NIP-62/86/98. Si es
  /// null se deriva del Host de cada pedido.
  ///
  /// Public relay URL (ws://...), for NIP-62/86/98. When
  /// null it is derived from each request's Host header.
  final String? urlPublica;

  /// NIP-13: dificultad PoW mínima exigida a cada EVENT.
  /// 0 (defecto) = no exige, no rompe clientes sin minar.
  ///
  /// NIP-13: minimum proof-of-work difficulty required of
  /// every EVENT. 0 (the default) requires none.
  final int dificultadMinimaPow;

  /// Sesiones negentropy NIP-77 vivas por conexión: subId -> estado.
  ///
  /// Live NIP-77 negentropy sessions per connection:
  /// subId to state.
  final negentropias = <ConexionWs, Map<String, Object>>{};

  /// Invitación NIP-43 (28935) viva por conexión: repetir el REQ
  /// reusa este evento en vez de acuñar otro claim y firmar de
  /// nuevo (ver limites.dart, maxClaimsPendientes). Si el claim
  /// ya se usó en un join, el próximo REQ acuña una nueva.
  ///
  /// Live NIP-43 invite (kind 28935) per connection: a
  /// repeated REQ reuses it instead of minting a new claim.
  final invitaciones = <ConexionWs, Evento>{};

  /// Techo de claims pendientes para la acuñación automática;
  /// configurable para testearlo sin acuñar 1.000.
  ///
  /// Cap on pending claims for automatic minting;
  /// configurable so tests need not mint 1,000.
  final int topeClaimsPendientes;

  /// Techo de registros Negentropy retenidos por conexión
  /// entre todas sus sesiones (ver limites.dart); configurable
  /// para testearlo sin sembrar 50.000 eventos.
  ///
  /// Cap on Negentropy records kept per connection across
  /// all its sessions; configurable for tests.
  final int topeRegistrosNeg;

  /// Cache GLOBAL de grupos NIP-29 (cache_grupos.dart):
  /// compartido por todas las sesiones de este almacén con su
  /// propio presupuesto MB, no por conexión.
  ///
  /// Global NIP-29 group cache, shared by every session of
  /// this store under its own MB budget, not per connection.
  final CacheGrupos cacheGruposGlobal;

  /// Vista del cache global de estados (compatibilidad con
  /// tests/banco que miden su tamaño).
  ///
  /// View of the global state cache (kept for tests and
  /// benches that measure its size).
  CacheLruBytes<String, Object?> get cacheGrupos => cacheGruposGlobal.estados;

  /// Live subscriptions per connection: subId to filters.
  final clientes = <ConexionWs, Map<String, List<Filtro>>>{};

  /// Índice de suscripciones por kind para la difusión en vivo:
  /// probar cada evento contra todas las suscripciones vivas
  /// cobraba O(conexiones x 20 subs x 10 filtros) en el hilo
  /// principal — medido con banco/bench_difusion_kinds.py, 90
  /// conexiones con 18.000 filtros de kinds ajenos subían el OK
  /// de un kind 1 de 3,83 a 4,92 ms de mediana, y al tope de
  /// 1.000 conexiones serían 200.000 filtros por evento. Un
  /// filtro con `kinds` solo puede coincidir si el kind del
  /// evento está en su lista (Filtro.coincide), así que cada
  /// suscripción se indexa bajo cada kind que pide; las que
  /// tienen algún filtro sin `kinds` van a [_subsSinKinds] y
  /// son candidatas siempre. Un filtro con `kinds: []` nunca
  /// coincide y no indexa nada. La semántica no cambia: la
  /// difusión prueba con coincide solo las candidatas, y una
  /// suscripción en ambos conjuntos se prueba una sola vez.
  final _subsPorKind = <int, Set<Suscripcion>>{};
  final _subsSinKinds = <Suscripcion>{};

  /// Tope de kinds de la unión para indexar por kind, como
  /// los topes de id/autor/tag de abajo: un REQ válido trae
  /// hasta 10 filtros x 1.000 kinds distintos, y sin tope la
  /// suscripción quedaba referenciada bajo los 10.000 kinds
  /// (200.000 referencias por conexión con sus 20 subs),
  /// retenidas mientras viviera y recorridas enteras al
  /// ponerla/quitarla — medido con
  /// banco/bench_difusion_kinds_grande.py, 30 conexiones x 20
  /// subs así tardaban 20,7 s en armarse y subían el RSS de
  /// 348 a 676 MB; con el tope, 11,4 s y 351 a 504 MB (lo
  /// que queda es la lista de kinds que el cliente mandó y
  /// el filtro retiene). Sobre el tope la suscripción va a [_subsSinKinds] (candidata siempre,
  /// probada con coincide, cuyo set de kinds es O(1)): no
  /// crea un peor caso nuevo por evento, porque omitir
  /// `kinds` ya deja la sub en ese conjunto con un REQ
  /// mínimo. Una lista honesta de kinds de feed queda muy
  /// por debajo de 64.
  static const _maxKindsIndice = 64;

  /// Suscripciones en ambos conjuntos (algún filtro sin
  /// `kinds` y otro con kinds): son las únicas que pueden
  /// salir dos veces de [candidatas]. Sin ninguna, armar las
  /// candidatas no necesita deduplicar — antes se armaba un
  /// Set de vistas nuevo por evento difundido, hasheando cada
  /// candidata aunque no hubiera solape posible, y eso solo
  /// costaba ~1,9 ms/evento con 1.800 candidatas kinds[1] de
  /// autor ajeno (banco/bench_candidatas.dart; por WS con
  /// usuarios Python, banco/bench_candidatas.py).
  final _subsMixtas = <Suscripcion>{};

  /// Índice por id para la difusión en vivo: una
  /// suscripción donde TODOS los filtros piden `ids`
  /// exactos (hex64, como exige el REQ) solo puede
  /// coincidir si el id del evento está en la unión de
  /// esos ids, así que se indexa bajo cada uno y no entra
  /// a ningún otro índice. Sin esto, 90 conexiones x 20
  /// subs solo-`ids`[ajeno] (el cliente que espera un
  /// evento puntual) caían en [_subsSinKinds] y eran 1.800
  /// candidatas probadas con coincide en cada evento
  /// honesto (~90 µs/evento en el hilo principal, banco/
  /// bench_difusion_id.dart; controles por WS con usuarios
  /// Python, banco/bench_difusion_id.py; al tope de 1.000
  /// conexiones serían 20.000, ~1 ms/evento). El tope de
  /// ids por suscripción acota las referencias que el
  /// índice multiplica: una lista grande sigue por kind/
  /// sin kinds, como antes. Un filtro sin `ids`, o con un
  /// id que no es hex64 exacto (prefijo), descalifica a
  /// toda la suscripción: ese filtro podría coincidir con
  /// cualquier id. Se prueba antes que autor y tag: es el
  /// índice más selectivo.
  final _subsPorId = <String, Set<Suscripcion>>{};
  static const _maxIdsIndice = 16;

  /// Índice por autor para la difusión en vivo: una
  /// suscripción donde TODOS los filtros piden `authors`
  /// exactos (hex64, como exige el REQ) solo puede coincidir
  /// si el autor del evento está en la unión de esos autores,
  /// así que se indexa bajo cada uno y no entra al índice por
  /// kind ni a [_subsSinKinds]. Sin esto, 90 conexiones x 20
  /// subs kinds[1] de un autor ajeno eran 1.800 candidatas
  /// probadas con coincide en cada kind 1 honesto (~89
  /// µs/evento en el hilo principal, banco/
  /// bench_difusion_autor.dart; por WS con usuarios Python,
  /// banco/bench_difusion_autor.py; al tope de 1.000
  /// conexiones serían 20.000, ~1 ms/evento). El tope de
  /// autores por suscripción acota las referencias que el
  /// índice multiplica: una lista de seguidos grande sigue
  /// por el índice de kind, como antes. Un filtro sin
  /// `authors`, o con un autor que no es hex64 exacto
  /// (prefijo), descalifica a toda la suscripción: ese filtro
  /// podría coincidir con cualquier autor.
  final _subsPorAutor = <String, Set<Suscripcion>>{};
  static const _maxAutoresIndice = 16;

  /// Índice por tag para la difusión en vivo: una
  /// suscripción donde TODOS los filtros comparten una letra
  /// de tag (`#t` hashtag, `#h` grupo, `#p` menciones) solo
  /// puede coincidir si el evento trae esa letra con un valor
  /// de la unión de los filtros, así que se indexa bajo cada
  /// (letra, valor) de la letra común con la unión más chica
  /// y no entra al índice por kind ni a [_subsSinKinds]. Sin
  /// esto, 90 conexiones x 20 subs kinds[1] #t[ajeno] eran
  /// 1.800 candidatas probadas con coincide en cada kind 1
  /// honesto (~336 µs/evento en el hilo principal, banco/
  /// bench_difusion_tag.dart; por WS con usuarios Python,
  /// banco/bench_difusion_tag.py; al tope de 1.000 conexiones
  /// serían 20.000, ~3,7 ms/evento). El tope de valores por
  /// suscripción acota las referencias que el índice
  /// multiplica: una lista grande sigue por el índice de
  /// kind, como antes. Se prueba después del índice por
  /// autor, que es más selectivo; un filtro sin la letra
  /// común descalifica a toda la suscripción.
  final _subsPorTag = <(String, String), Set<Suscripcion>>{};
  static const _maxValoresTagIndice = 16;

  /// (letra común, unión de valores) de una suscripción
  /// indexable por tag (ver [_subsPorTag]), o null si va por
  /// kind/sin kinds. La unión vacía (todos los filtros con
  /// esa letra en `[]`) nunca coincide y no se indexa en
  /// ningún lado.
  (String, Set<String>)? _tagDe(List<Filtro> filtros) {
    if (filtros.isEmpty) return null;
    var comunes = filtros.first.tagsFiltro.keys.toSet();
    for (final f in filtros.skip(1)) {
      comunes.retainWhere(f.tagsFiltro.containsKey);
      if (comunes.isEmpty) return null;
    }
    (String, Set<String>)? mejor;
    for (final letra in comunes) {
      final valores = <String>{};
      var pasaTope = false;
      for (final f in filtros) {
        for (final valor in f.tagsFiltro[letra]!) {
          valores.add(valor);
          if (valores.length > _maxValoresTagIndice) {
            pasaTope = true;
            break;
          }
        }
        if (pasaTope) break;
      }
      if (pasaTope) continue;
      if (mejor == null || valores.length < mejor.$2.length) {
        mejor = (letra, valores);
        if (valores.isEmpty) break;
      }
    }
    return mejor;
  }

  /// Ids exactos de una suscripción indexable por id
  /// (ver [_subsPorId]), o null si va por otro índice. La
  /// unión vacía (todos los filtros con `ids: []`) nunca
  /// coincide y no se indexa en ningún lado.
  Set<String>? _idsDe(List<Filtro> filtros) {
    if (filtros.isEmpty) return null;
    final ids = <String>{};
    for (final f in filtros) {
      final delFiltro = f.ids;
      if (delFiltro == null) return null;
      for (final id in delFiltro) {
        if (id.length != 64) return null;
        ids.add(id);
        if (ids.length > _maxIdsIndice) return null;
      }
    }
    return ids;
  }

  /// Autores exactos de una suscripción indexable por autor
  /// (ver [_subsPorAutor]), o null si va por kind/sin kinds.
  /// La unión vacía (todos los filtros con `authors: []`)
  /// nunca coincide y no se indexa en ningún lado.
  Set<String>? _autoresDe(List<Filtro> filtros) {
    if (filtros.isEmpty) return null;
    final autores = <String>{};
    for (final f in filtros) {
      final delFiltro = f.authors;
      if (delFiltro == null) return null;
      for (final autor in delFiltro) {
        if (autor.length != 64) return null;
        autores.add(autor);
        if (autores.length > _maxAutoresIndice) return null;
      }
    }
    return autores;
  }

  /// (kinds pedidos, ¿va a sin-kinds?) de una suscripción,
  /// para indexarla y desindexarla igual. Va a sin-kinds si
  /// algún filtro no trae `kinds` o si la unión pasa
  /// [_maxKindsIndice] (ahí kinds vuelve vacío: no se indexa
  /// bajo ningún kind y no es mixta). El corte es temprano:
  /// poner/quitar una sub de 10.000 kinds no arma la unión
  /// entera para decidir.
  (Set<int>, bool) _kindsDe(List<Filtro> filtros) {
    final kinds = <int>{};
    var sinKinds = false;
    for (final f in filtros) {
      if (f.kinds == null) {
        sinKinds = true;
      } else {
        for (final kind in f.kinds!) {
          kinds.add(kind);
          if (kinds.length > _maxKindsIndice) return (const {}, true);
        }
      }
    }
    return (kinds, sinKinds);
  }

  /// Registra o reemplaza la suscripción [subId] de [ws]
  /// (clientes + índices por id/kind/autor/tag, en el mismo paso).
  ///
  /// Registers or replaces subscription [subId] of [ws] in
  /// the client map and the id/kind/author/tag indexes, in
  /// the same step.
  void ponerSuscripcion(ConexionWs ws, String subId, List<Filtro> filtros) {
    final subs = clientes[ws];
    if (subs == null) return;
    quitarSuscripcion(ws, subId);
    subs[subId] = filtros;
    final ref = (ws: ws, subId: subId, filtros: filtros);
    final ids = _idsDe(filtros);
    if (ids != null) {
      for (final id in ids) {
        _subsPorId.putIfAbsent(id, () => {}).add(ref);
      }
      return;
    }
    final autores = _autoresDe(filtros);
    if (autores != null) {
      for (final autor in autores) {
        _subsPorAutor.putIfAbsent(autor, () => {}).add(ref);
      }
      return;
    }
    final tag = _tagDe(filtros);
    if (tag != null) {
      for (final valor in tag.$2) {
        _subsPorTag.putIfAbsent((tag.$1, valor), () => {}).add(ref);
      }
      return;
    }
    final (kinds, sinKinds) = _kindsDe(filtros);
    if (sinKinds) {
      _subsSinKinds.add(ref);
      if (kinds.isNotEmpty) _subsMixtas.add(ref);
    }
    for (final kind in kinds) {
      _subsPorKind.putIfAbsent(kind, () => {}).add(ref);
    }
  }

  /// Baja la suscripción [subId] de [ws] (CLOSE, REQ rechazado
  /// o reemplazado, desconexión): clientes e índice a la vez,
  /// así ninguna referencia queda viva tras el cierre.
  ///
  /// Drops subscription [subId] of [ws] (CLOSE, rejected or
  /// replaced REQ, disconnect) from the map and the indexes
  /// at once, so no reference outlives the close.
  void quitarSuscripcion(ConexionWs ws, String subId) {
    final filtros = clientes[ws]?.remove(subId);
    if (filtros == null) return;
    final ref = (ws: ws, subId: subId, filtros: filtros);
    final ids = _idsDe(filtros);
    if (ids != null) {
      for (final id in ids) {
        final cubeta = _subsPorId[id];
        if (cubeta != null && cubeta.remove(ref) && cubeta.isEmpty) {
          _subsPorId.remove(id);
        }
      }
      return;
    }
    final autores = _autoresDe(filtros);
    if (autores != null) {
      for (final autor in autores) {
        final cubeta = _subsPorAutor[autor];
        if (cubeta != null && cubeta.remove(ref) && cubeta.isEmpty) {
          _subsPorAutor.remove(autor);
        }
      }
      return;
    }
    final tag = _tagDe(filtros);
    if (tag != null) {
      for (final valor in tag.$2) {
        final clave = (tag.$1, valor);
        final cubeta = _subsPorTag[clave];
        if (cubeta != null && cubeta.remove(ref) && cubeta.isEmpty) {
          _subsPorTag.remove(clave);
        }
      }
      return;
    }
    _subsSinKinds.remove(ref);
    _subsMixtas.remove(ref);
    for (final kind in _kindsDe(filtros).$1) {
      final cubeta = _subsPorKind[kind];
      if (cubeta != null && cubeta.remove(ref) && cubeta.isEmpty) {
        _subsPorKind.remove(kind);
      }
    }
  }

  /// Suscripciones que pueden coincidir con [evento]: las sin
  /// `kinds`, las indexadas bajo su kind, las indexadas bajo
  /// su id, las indexadas bajo su autor y las indexadas bajo
  /// algún (letra, valor) de sus tags, sin repetir la que
  /// está en dos conjuntos. Las de id, autor y tag nunca
  /// están en los otros, así que los
  /// únicos solapes posibles son sin-kinds ∩ kind (mixtas) y
  /// una de tag bajo dos valores que el evento trae a la vez:
  /// sin esos solapes se itera cada conjunto tal cual (o se
  /// concatenan sin hashear) y solo con ellos se paga el
  /// `contains`/Set de vistas por candidata. El iterable
  /// devuelto puede ser el conjunto vivo, como antes: quien
  /// difunde no da de baja suscripciones en el mismo paso (la
  /// saturación de la cola difiere la baja a un microtask,
  /// ver [registrar]).
  ///
  /// Subscriptions that could match [evento]: the kindless
  /// ones plus those indexed under its kind, id, author or
  /// a tag (letter, value) pair, without repeats. Callers
  /// still confirm each candidate with the filter itself.
  Iterable<Suscripcion> candidatas(Evento evento) {
    final porKind = _subsPorKind[evento.kind];
    final porId = _subsPorId[evento.id];
    final porAutor = _subsPorAutor[evento.pubkey];
    final hayKind = porKind != null && porKind.isNotEmpty;
    final hayId = porId != null && porId.isNotEmpty;
    final hayAutor = porAutor != null && porAutor.isNotEmpty;
    // Cubetas de tag que el evento toca, sin repetir la misma
    // cubeta si el evento repite el valor.
    final porTag = <Set<Suscripcion>>[];
    if (_subsPorTag.isNotEmpty) {
      for (final t in evento.tags) {
        if (t.length < 2 || t[0].length != 1) continue;
        final cubeta = _subsPorTag[(t[0], t[1])];
        if (cubeta != null &&
            cubeta.isNotEmpty &&
            !porTag.any((c) => identical(c, cubeta))) {
          porTag.add(cubeta);
        }
      }
    }
    final fuentes = (_subsSinKinds.isEmpty ? 0 : 1) +
        (hayKind ? 1 : 0) +
        (hayId ? 1 : 0) +
        (hayAutor ? 1 : 0) +
        porTag.length;
    if (fuentes == 0) return const [];
    if (fuentes == 1) {
      if (_subsSinKinds.isNotEmpty) return _subsSinKinds;
      if (hayKind) return porKind;
      if (hayId) return porId;
      if (hayAutor) return porAutor;
      return porTag.single;
    }
    return () sync* {
      yield* _subsSinKinds;
      if (hayKind) {
        if (_subsMixtas.isEmpty) {
          yield* porKind;
        } else {
          for (final sub in porKind) {
            if (!_subsSinKinds.contains(sub)) yield sub;
          }
        }
      }
      if (hayId) yield* porId;
      if (hayAutor) yield* porAutor;
      if (porTag.length == 1) {
        yield* porTag.single;
      } else if (porTag.length > 1) {
        final vistas = <Suscripcion>{};
        for (final cubeta in porTag) {
          for (final sub in cubeta) {
            if (vistas.add(sub)) yield sub;
          }
        }
      }
    }();
  }

  /// Topes de conexiones WS (ver limites.dart); configurables
  /// para testearlos sin abrir 100 conexiones.
  ///
  /// WebSocket connection caps (see limites.dart);
  /// configurable so tests need not open 100 connections.
  final int topeConexionesPorIp;
  final int topeConexiones;

  /// Tope de la cola de salida por conexión (ver limites.dart);
  /// configurable para testear el corte sin difundir 16 MiB.
  ///
  /// Per-connection outbound queue cap (see limites.dart);
  /// configurable to test the cutoff without 16 MiB.
  final int topeColaSalida;

  /// Cola de salida de cada conexión viva (backpressure).
  ///
  /// Bounded outbound queue of each live connection
  /// (backpressure).
  final colas = <ConexionWs, ColaSalida>{};

  /// Registra una conexión recién upgradeada: suscripciones
  /// vacías, IP para el cupo y bomba de salida acotada. Si la
  /// cola se satura (cliente que no lee), se corta esa conexión:
  /// se olvida en un microtask —la saturación puede pasar en
  /// plena difusión iterando clientes— y el socket se cierra
  /// cuando la bomba termina; si el cliente nunca drena, lo
  /// mata el ping sin pong y el buffer interno ya es acotado.
  /// Mientras tanto _alMensaje ignora lo que mande: sin registro
  /// en clientes no hay handler que lo atienda.
  ///
  /// Registers a freshly upgraded connection: empty
  /// subscriptions, its IP for the quota and a bounded
  /// outbound pump. A saturated queue (a client that does
  /// not read) drops that connection and cools its IP down.
  void registrar(ConexionWs ws, String ip) {
    clientes[ws] = {};
    ips[ws] = ip;
    late final ColaSalida cola;
    cola = ColaSalida(topeColaSalida, alSaturar: () {
      // Consumidor lento = desconexión por abuso: la IP enfría
      // antes de poder reconectar (config reconexion_espera).
      marcarAbusoIp(ip);
      Future.microtask(() async {
        olvidar(ws);
        await cola.bombaTerminada
            .timeout(const Duration(seconds: 5), onTimeout: () {});
        try {
          await ws.cerrar(1008, 'consumidor lento: cola de salida llena');
        } catch (_) {}
      });
    });
    colas[ws] = cola;
    cola.bombear(ws);
  }

  /// Cierre ordenado al detener el relay: esperar que la bomba
  /// entregue lo encolado antes del frame close; si no drena
  /// en 2 s se cierra igual (cerrar destruye tras su tope).
  ///
  /// Orderly close when stopping the relay: waits for the
  /// pump to deliver what is queued before the close frame;
  /// if it does not drain in 2 seconds it closes anyway.
  Future<void> cerrarConexion(ConexionWs ws) async {
    final cola = colas[ws];
    olvidar(ws);
    if (cola != null) {
      await cola.bombaTerminada
          .timeout(const Duration(seconds: 2), onTimeout: () {});
    }
    try {
      await ws.cerrar();
    } catch (_) {}
  }

  /// IP de cada conexión viva y conteo por IP. La reserva se
  /// hace antes del upgrade (sincrónica, sin carrera entre
  /// pedidos simultáneos) y se libera al cerrar o si el
  /// upgrade falla.
  ///
  /// IP of each live connection; the quota reservation is
  /// made before the upgrade and released on close or on a
  /// failed upgrade.
  final ips = <ConexionWs, String>{};
  final _conexionesPorIp = <String, int>{};
  var _conexiones = 0;

  /// Reserves one connection slot for [ip]; false when the
  /// global or per-IP cap is already reached.
  bool reservarConexion(String ip) {
    if (_conexiones >= topeConexiones ||
        (_conexionesPorIp[ip] ?? 0) >= topeConexionesPorIp) {
      return false;
    }
    _conexiones++;
    _conexionesPorIp[ip] = (_conexionesPorIp[ip] ?? 0) + 1;
    return true;
  }

  /// Releases a slot previously reserved for [ip].
  void liberarReserva(String ip) {
    _conexiones--;
    final quedan = (_conexionesPorIp[ip] ?? 1) - 1;
    if (quedan <= 0) {
      _conexionesPorIp.remove(ip);
    } else {
      _conexionesPorIp[ip] = quedan;
    }
  }

  /// NIP-42: desafío AUTH emitido por conexión y pubkeys ya
  /// autenticadas en ella. El desafío se emite cuando hace falta
  /// (p. ej. pedir kind 1059, NIP-17), no al conectar, para no
  /// romper clientes que no conocen AUTH.
  ///
  /// NIP-42: AUTH challenge issued per connection and the
  /// pubkeys already authenticated on it. The challenge is
  /// issued on demand, not on connect.
  final desafios = <ConexionWs, String>{};
  final autenticados = <ConexionWs, Set<String>>{};

  /// Rate limit por conexión (ver limites.dart).
  ///
  /// Per-connection rate limit buckets (see limites.dart).
  final cubetas = <ConexionWs, CubetaTokens>{};

  /// True if [ws] may send another message within its
  /// per-connection rate limit.
  bool permitirMensaje(ConexionWs ws) => cubetas
      .putIfAbsent(
          ws,
          () => CubetaTokens(
              rafaga: config.rafagaMensajes,
              porSegundo: config.mensajesPorSegundo))
      .permitir();

  /// Enfriamiento de reconexión por IP tras abuso
  /// (config.reconexionEsperaSegundos; 0 = desactivado): IP ->
  /// instante hasta el que el upgrade WS se rechaza 429. Solo
  /// se marca por abuso (cola de salida llena, exceso de
  /// conexiones, rate-limit sostenido), nunca por una
  /// desconexión normal: el honesto reconecta al instante.
  final _enfriamientoIp = <String, DateTime>{};
  final _rechazosRate = <ConexionWs, int>{};

  /// Marks [ip] as abusive: it must wait out the configured
  /// reconnect cooldown before upgrading again. Never called
  /// for a normal disconnect.
  void marcarAbusoIp(String ip) {
    final espera = config.reconexionEsperaSegundos;
    if (espera <= 0 || ip.isEmpty) return;
    _enfriamientoIp[ip] = DateTime.now().add(Duration(seconds: espera));
    // Poda: el mapa no crece con IPs viejas ya enfriadas.
    if (_enfriamientoIp.length > 4096) {
      final ahora = DateTime.now();
      _enfriamientoIp.removeWhere((_, fin) => fin.isBefore(ahora));
    }
  }

  /// Segundos que le faltan a [ip] para reconectar (0 = puede).
  ///
  /// Seconds [ip] still has to wait before reconnecting
  /// (0 means it may connect now).
  int esperaReconexionSegundos(String ip) {
    final fin = _enfriamientoIp[ip];
    if (fin == null) return 0;
    final falta = fin.difference(DateTime.now()).inSeconds;
    if (falta <= 0) {
      _enfriamientoIp.remove(ip);
      return 0;
    }
    return falta + 1;
  }

  /// Cuenta un rechazo por rate-limit; true si ya es sostenido
  /// (200 rechazos en la conexión) y hay que cortar + enfriar.
  ///
  /// Counts a rate-limit rejection; true once it is sustained
  /// (200 on the connection) and it must be cut and cooled.
  bool registrarRechazoRate(ConexionWs ws) {
    final n = (_rechazosRate[ws] ?? 0) + 1;
    _rechazosRate[ws] = n;
    if (n < 200) return false;
    final ip = ips[ws];
    if (ip != null) marcarAbusoIp(ip);
    return true;
  }

  /// Tope del aviso rate-limited por conexión (ver limites.dart):
  /// rechazar en silencio, avisar como mucho 1 vez/s.
  ///
  /// Cap on rate-limited notices per connection: reject
  /// silently, warn at most once per second.
  final avisosRate = <ConexionWs, AvisoLimitado>{};

  /// True if a rate-limited notice may be sent to [ws] now.
  bool debeAvisarRateLimit(ConexionWs ws) =>
      avisosRate.putIfAbsent(ws, AvisoLimitado.new).debeAvisar();

  /// Rate limit HTTP por IP (ver limites.dart); configurable
  /// para testearlo sin hacer 60 pedidos.
  ///
  /// HTTP rate limit per IP (see limites.dart); configurable
  /// so tests need not make 60 requests.
  final int rafagaHttp;
  final int httpPorSegundo;

  /// Cubetas por IP (HTTP y upgrade WS) con poda: ver
  /// [_CubetasPorIp].
  late final _cubetasHttp = _CubetasPorIp(rafagaHttp, httpPorSegundo);
  late final _cubetasUpgrade = _CubetasPorIp(rafagaUpgrade, upgradePorSegundo);

  /// Rate limit de upgrades WS por IP; configurable para
  /// testearlo sin hacer 120 handshakes (ver limites.dart).
  ///
  /// WebSocket upgrade rate limit per IP; configurable so
  /// tests need not make 120 handshakes.
  final int rafagaUpgrade;
  final int upgradePorSegundo;

  /// Cubeta global de upgrades: acota el churn rotando IPs,
  /// donde cada IP nueva trae su ráfaga entera.
  final _cubetaUpgradeTotal = CubetaTokens(
      rafaga: rafagaUpgradeTotal, porSegundo: upgradesTotalesPorSegundo);

  /// IPs con cubeta HTTP viva (para tests/diagnóstico).
  ///
  /// IPs with a live HTTP bucket (for tests and diagnostics).
  int get cantidadCubetasHttp => _cubetasHttp.cantidad;

  /// True if an HTTP request from [ip] is within its rate limit.
  bool permitirHttp(String ip) => _cubetasHttp.permitir(ip);

  /// true si el upgrade WS de [ip] entra en ritmo (cubeta por
  /// IP y global); false = churn, rechazar 429 sin reservar
  /// cupo ni pagar el handshake. La global se cobra solo si la
  /// de la IP dejó pasar: una IP en churn no gasta la ráfaga
  /// global de los demás.
  ///
  /// True if a WebSocket upgrade from [ip] is within pace
  /// (per-IP and global buckets); false means churn, reject
  /// with 429 before reserving a slot or handshaking.
  bool permitirUpgrade(String ip) =>
      _cubetasUpgrade.permitir(ip) && _cubetaUpgradeTotal.permitir();

  /// Manda el desafío AUTH de la conexión, generándolo solo la
  /// primera vez: el desafío es por conexión y se reusa (ver
  /// limites.dart, maxAutenticadosPorConexion), pero cada
  /// REQ/COUNT/NEG-OPEN/EVENT que exige auth volvía a llamar
  /// acá y se generaba uno nuevo (Random.secure + 32 bytes a
  /// hex, ~60-90 µs en el hilo principal) pisando el anterior.
  /// Un cliente sin autenticar cobraba ese costo 20 veces/s por
  /// conexión pidiendo kinds[1059] (x100 conexiones por IP), y
  /// el AUTH que un cliente honesto ya estaba firmando con el
  /// primer desafío quedaba inválido si otra suscripción suya
  /// disparaba un segundo desafío en el medio — medido con
  /// banco/bench_desafio_auth.py: 50 REQ en una conexión, 50
  /// desafíos distintos y el AUTH con el primero rechazado por
  /// challenge que no coincide. Re-mandar el mismo no cambia
  /// la semántica (el cliente que no lo vio lo recibe igual) y
  /// el costo por pedido queda en el jsonEncode del AUTH.
  ///
  /// Sends the connection's AUTH challenge, generating it
  /// only the first time: it is per connection and reused,
  /// so an AUTH already being signed stays valid.
  String emitirDesafio(ConexionWs ws) {
    var desafio = desafios[ws];
    if (desafio == null) {
      final rnd = Random.secure();
      desafio = bytesAHex(List.generate(32, (_) => rnd.nextInt(256)));
      desafios[ws] = desafio;
    }
    enviar(ws, ['AUTH', desafio]);
    return desafio;
  }

  /// Forgets [ws] completely: releases its IP slot, drops its
  /// subscriptions from every index and clears its AUTH,
  /// negentropy, invite, rate-limit and queue state.
  /// Idempotent; safe to call twice.
  void olvidar(ConexionWs ws) {
    // Idempotente: onDone y detener() pueden llamarla dos veces.
    final ip = ips.remove(ws);
    if (ip != null) liberarReserva(ip);
    // Bajar las suscripciones de los índices por id/kind/autor/tag antes de
    // soltar la conexión: si no, la difusión seguiría probando
    // (y reteniendo) los filtros de un cliente que ya se fue.
    for (final subId in clientes[ws]?.keys.toList() ?? const <String>[]) {
      quitarSuscripcion(ws, subId);
    }
    clientes.remove(ws);
    desafios.remove(ws);
    autenticados.remove(ws);
    negentropias.remove(ws);
    invitaciones.remove(ws);
    cubetas.remove(ws);
    _rechazosRate.remove(ws);
    avisosRate.remove(ws);
    colas.remove(ws)?.cerrar();
  }

  /// Sends a wire message (a JSON array) to [ws], bounding
  /// echoed control text (OK/CLOSED/NOTICE/NEG-ERR) first.
  void enviar(ConexionWs ws, List<dynamic> mensaje) {
    // Red de seguridad del eco (ver limites.dart, ecoAcotado):
    // las respuestas de control nunca necesitan más de
    // maxEcoControl caracteres por elemento; un motivo que cita
    // un tag gigante o un id mal formado no infla la salida.
    // EVENT/EOSE/COUNT/AUTH/NEG-MSG no se tocan: llevan eventos
    // o ids ya validados.
    if (mensaje.isNotEmpty &&
        const {'OK', 'CLOSED', 'NOTICE', 'NEG-ERR'}.contains(mensaje[0])) {
      mensaje = [
        for (final e in mensaje) e is String ? ecoAcotado(e, maxEcoControl) : e,
      ];
    }
    enviarTexto(ws, jsonEncode(mensaje));
  }

  /// Manda un mensaje en texto: va a la cola de salida acotada
  /// de la conexión, que lo codifica a UTF-8 una sola vez; sin
  /// cola (ya olvidada/cortada) se descarta en silencio.
  ///
  /// Sends a text message through the connection's bounded
  /// outbound queue, UTF-8 encoded once; silently dropped
  /// when there is no queue (already forgotten or cut).
  void enviarTexto(ConexionWs ws, String texto) {
    colas[ws]?.encolar(texto);
  }

  /// Manda un mensaje ya en bytes UTF-8: la difusión codifica
  /// una vez por subId y comparte los mismos bytes entre
  /// suscriptores (difusion.dart), sin re-codificar por
  /// conexión. Sin cola se descarta en silencio.
  ///
  /// Sends already UTF-8-encoded bytes: broadcast encodes
  /// once per subId and shares the bytes across subscribers.
  /// Silently dropped when there is no queue.
  void enviarBytes(ConexionWs ws, Uint8List bytes) {
    colas[ws]?.encolarBytes(bytes);
  }

  /// Espera a que la cola de salida de [ws] drene (REQ grande
  /// por tandas, ver cola_salida.dart).
  ///
  /// Waits for [ws]'s outbound queue to drain (large REQ
  /// replies go out in batches).
  Future<void> esperarDrenaje(ConexionWs ws) =>
      colas[ws]?.esperarDrenaje() ?? Future<void>.value();
}

/// Cubeta de tokens por IP con último uso (ms), para podar:
/// sin poda, un atacante rotando IPs haría crecer el mapa sin
/// límite. Al pasar 4.096 IPs se descartan las que ya
/// recargaron la cubeta entera (inactivas rafaga/porSegundo
/// segundos): su estado equivale a una cubeta nueva, así que
/// podarlas no cambia ninguna decisión. La poda se amortiza a
/// un escaneo por segundo como máximo: sin amortizar, cada
/// pedido escaneaba el mapa entero (medido con
/// banco/bench_http_ips.py rotando IPs por 127.0.0.0/8: el
/// mapa en régimen guarda las IPs de la ventana de
/// inactividad, ~10.000 a 3.563 GET/s, y cada GET pagaba
/// ~140 µs de escaneo en el hilo principal; un REQ honesto
/// pasó de 0,49 a 1,74 ms de mediana; amortizada, 4.352–
/// 4.585 GET/s y el honesto a 0,67–0,72 ms). Podar tarde es
/// seguro: una cubeta ya recargada decide igual que una
/// nueva, se la descarte ahora o un segundo después. Y el
/// mapa no crece sin techo entre podas: entran solo las IPs
/// que el hilo principal alcanza a atender en esa ventana.
///
/// Per-IP token buckets with last-use pruning, so rotating
/// IPs cannot grow the map without bound; pruning is
/// amortized to at most one scan per second.
class _CubetasPorIp {
  _CubetasPorIp(this.rafaga, this.porSegundo);

  final int rafaga;
  final int porSegundo;
  final _cubetas = <String, (CubetaTokens, int)>{};
  var _ultimaPodaMs = 0;

  int get cantidad => _cubetas.length;

  bool permitir(String ip) {
    final ahora = DateTime.now().millisecondsSinceEpoch;
    if (_cubetas.length > 4096 && ahora - _ultimaPodaMs >= 1000) {
      _ultimaPodaMs = ahora;
      final inactivaMs = rafaga * 1000 ~/ porSegundo;
      _cubetas.removeWhere((_, v) => ahora - v.$2 >= inactivaMs);
    }
    final cubeta = _cubetas[ip]?.$1 ??
        CubetaTokens(rafaga: rafaga, porSegundo: porSegundo);
    _cubetas[ip] = (cubeta, ahora);
    return cubeta.permitir();
  }
}
