/// Caches acotadas de grupos NIP-29, GLOBALES por almacén:
/// estado por id y conjuntos de grupos ocultos por conjunto de
/// autenticados, compartidos por todas las sesiones del relay.
///
/// Antes eran por sesión (2048 estados + 64 conjuntos por
/// conexión): con 1.000 conexiones el techo teórico era
/// 2 millones de estados, aunque el estado de un grupo es el
/// mismo para todos. Ahora hay un solo cache por almacén con
/// su propio presupuesto MB ([cache] grupos_mb en relay.toml,
/// config_relay.dart; 3/4 estados, 1/4 conjuntos ocultos) y
/// desalojo LRU por bytes estimados: se va el más viejo. Dos
/// relays/almacenes en el mismo proceso no se comparten nada
/// (clave débil por almacén).
///
/// Bounded NIP-29 group caches, GLOBAL per store: group state
/// by id and hidden-group sets by authenticated set, shared by
/// every relay session. There is one cache per store with its
/// own MB budget (the groups budget in relay.toml; three
/// quarters for states, one quarter for hidden sets) and LRU
/// eviction by estimated bytes: the oldest entry goes first.
/// Two relays or stores in the same process share nothing
/// (the cache is keyed weakly by store).
library;

import 'almacen_sqlite.dart';
import 'cache_lru.dart';
import 'config_relay.dart';
import 'estado_grupo.dart';
import 'sesion.dart';

/// Cache global de grupos de un almacén. Los sets de [ocultos]
/// se comparten entre pedidos: no mutarlos.
///
/// The global group cache of one store. The [ocultos] sets are
/// shared between requests: do not mutate them.
class CacheGrupos {
  /// Creates the cache with the byte budgets from [config]:
  /// three quarters for group states, one quarter for hidden
  /// sets.
  CacheGrupos(this.config)
      : estados = CacheLruBytes<String, Object?>(
          presupuestoBytes: config.bytesGrupos * 3 ~/ 4,
          estimarBytes: _estimarEstado,
        ),
        ocultos = CacheLruBytes<String,
            ({Set<String> mensajes, Set<String> metadatos})>(
          presupuestoBytes: config.bytesGrupos ~/ 4,
          estimarBytes: (clave, v) =>
              clave.length +
              64 +
              v.mensajes.fold<int>(0, (s, id) => s + id.length + 48) +
              v.metadatos.fold<int>(0, (s, id) => s + id.length + 48),
        );

  /// The relay configuration the byte budgets came from.
  final ConfigRelay config;

  /// Estado reconstruido por id de grupo (EstadoGrupo?; null =
  /// no es grupo gestionado, también se cachea).
  ///
  /// Rebuilt state by group id (an EstadoGrupo, or null when
  /// the id is not a managed group; null is cached too).
  final CacheLruBytes<String, Object?> estados;

  /// Grupos ocultos por conjunto de autenticados: corre en cada
  /// REQ/COUNT/NEG-OPEN y sin cache pagaba 2 SELECT DISTINCT de
  /// ids de grupo + recorrer todos los grupos por pedido (5.000
  /// grupos privados/ocultos: REQ kinds[1] limit=1 48,1 ms de
  /// mediana, banco/bench_grupos.py).
  ///
  /// Hidden groups by authenticated set. This runs on every
  /// REQ, COUNT and NEG-OPEN, and without a cache each request
  /// paid two SELECT DISTINCT scans plus a walk over every
  /// group.
  final CacheLruBytes<String, ({Set<String> mensajes, Set<String> metadatos})>
      ocultos;

  /// Bytes estimados de un estado: id + miembros/roles/campos/
  /// pins con overhead por entrada. Un id falso gigante (tag h
  /// de hasta ~128 KiB) cuesta lo que ocupa y desaloja acorde.
  static int _estimarEstado(String id, Object? estado) {
    var bytes = id.length + 64;
    if (estado is EstadoGrupo) {
      bytes += estado.miembros.fold<int>(0, (s, m) => s + m.length + 48);
      bytes += estado.roles.values.fold<int>(
          0,
          (s, roles) =>
              s + roles.fold<int>(0, (r, rol) => r + rol.length + 32));
      bytes += estado.campos.entries
          .fold<int>(0, (s, e) => s + e.key.length + e.value.length + 48);
      bytes += estado.pins.fold<int>(
          0, (s, pin) => s + pin.fold<int>(0, (r, v) => r + v.length + 32));
    }
    return bytes;
  }

  /// Invalida un grupo (o todos) y los conjuntos ocultos: un
  /// cambio de grupo/membresía/flags afecta a todas las
  /// sesiones, así que la invalidación global es la correcta.
  ///
  /// Invalidates one group (or all of them when [id] is null)
  /// and always clears the hidden sets: a group, membership or
  /// flag change affects every session, so global invalidation
  /// is the correct one. Evicted state is rebuilt from the
  /// stored events on next use.
  void invalidar([String? id]) {
    if (id == null) {
      estados.clear();
    } else {
      estados.remove(id);
    }
    ocultos.clear();
  }
}

/// Un cache por almacén, con clave débil: si el almacén muere,
/// su cache muere con él. El presupuesto del primero que lo
/// crea manda (todas las sesiones de un relay comparten el
/// mismo presupuesto en la práctica).
final _porAlmacen = Expando<CacheGrupos>('cacheGrupos');

/// Returns the global group cache of [almacen], creating it
/// with [config] on first use. One cache per store, held by a
/// weak key: when the store dies, its cache dies with it. The
/// budget of whoever creates it first wins.
CacheGrupos cacheGruposDe(AlmacenSqlite almacen, ConfigRelay config) =>
    _porAlmacen[almacen] ??= CacheGrupos(config);

/// Sin
/// tope crecían para siempre con claves que elige el cliente:
/// el cache de estados se llena con el tag `h` de cualquier
/// EVENT difundido (ids falsos, de hasta ~128 KiB el valor) y
/// el de ocultos con cada conjunto autenticado nuevo, copiando
/// el set de grupos privados entero por entrada. Medido con
/// banco/bench_cache_grupos.dart: 20.000 ids falsos de 256
/// caracteres = 20.000 entradas y RSS +39,4 MB; 1.000 conjuntos
/// autenticados con 1.000 grupos privados = RSS +53,2 MB.
/// Desalojar es seguro: el estado se reconstruye de los eventos
/// guardados y el resultado de ocultos se recalcula.
/// Invalida el cache global de grupos del relay de [sesion]:
/// todo cambio de grupo/membresía/flags pasa por acá
/// (moderación, join/leave, metadata 39000-39005, borrado
/// NIP-09, vanish, banevent NIP-86).
///
/// Invalidates the global group cache of [sesion]'s relay:
/// every group, membership or flag change goes through here
/// (moderation, join/leave, metadata kinds 39000-39005,
/// NIP-09 deletion, vanish, NIP-86 banevent). With no [id],
/// all cached states are dropped; the hidden sets always are.
void invalidarCacheGrupo(Sesion sesion, [String? id]) =>
    sesion.cacheGruposGlobal.invalidar(id);
