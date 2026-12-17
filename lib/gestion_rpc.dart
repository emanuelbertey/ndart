/// NIP-86 Relay Management API: JSON-RPC por HTTP en la misma URI
/// del WebSocket, autorizado con evento NIP-98 (kind 27235, tags
/// u/method/payload) firmado por un admin (identidad del relay o
/// admins configurados). Sin admin válido: 401.
///
/// NIP-86 Relay Management API: JSON-RPC over HTTP on the same URI
/// as the WebSocket, authorized with a NIP-98 event (kind 27235,
/// u/method/payload tags) signed by an admin (the relay identity
/// or a configured admin). Without a valid admin: 401.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'acceso.dart';
import 'autorizacion_http.dart';
import 'cache_grupos.dart';
import 'limites.dart';
import 'pool_verificacion.dart';
import 'sesion.dart';

/// The NIP-86 method names this relay supports, returned as-is
/// by the `supportedmethods` RPC call.
const metodos86 = [
  'supportedmethods',
  'banpubkey',
  'unbanpubkey',
  'listbannedpubkeys',
  'allowpubkey',
  'unallowpubkey',
  'listallowedpubkeys',
  'createrole',
  'editrole',
  'deleterole',
  'assignrole',
  'unassignrole',
  'listclaims',
  'createclaim',
  'deleteclaim',
  'listeventsneedingmoderation',
  'allowevent',
  'unallowevent',
  'banevent',
  'unbanevent',
  'listbannedevents',
  'listallowedevents',
  'changerelayname',
  'changerelaydescription',
  'changerelayicon',
  'allowkind',
  'disallowkind',
  'listallowedkinds',
  'listdisallowedkinds',
  'blockip',
  'unblockip',
  'listblockedips',
];

bool _esAdmin(Sesion s, String pubkey) =>
    s.admins.contains(pubkey) || s.identidad?.publicKey == pubkey;

/// Valida el header Authorization NIP-98 (lib/autorizacion_http.dart)
/// y que el firmante sea admin. El tag `u` tiene que ser la URL
/// de este pedido (path y query incluidos, en cualquiera de las
/// variantes ws/http del relay) y `payload` el sha256 del cuerpo
/// exacto, obligatorio en 86.
///
/// Orden pensado contra inundación (banco/bench_rpc_firma.py:
/// 8 conexiones con tokens de id válido y firma basura reclamando
/// la pubkey admin forzaban ~427 verificaciones Schnorr/s en el
/// hilo principal y un REQ honesto pasaba de 0,3 a 18 ms de
/// mediana): primero lo barato (formato/id/ventana/tags), después
/// que la pubkey reclamada sea admin —un token de no-admin ni
/// llega a la firma— y la firma Schnorr va al pool de isolates
/// como en EVENT/AUTH, con backpressure si la cola está llena.
///
/// Validates the NIP-98 Authorization header and that the signer
/// is an admin: the `u` tag must be this request's URL and
/// `payload` the SHA-256 of the exact body. Cheap checks run
/// first, a non-admin token never reaches signature checking,
/// and the Schnorr verification goes to the isolate pool with
/// backpressure, so forged admin tokens cannot flood the main
/// thread. Returns the admin pubkey, or null, plus whether the
/// verification pool was saturated.
Future<({String? pubkey, bool saturado})> _autorizado(
    Sesion sesion, HttpRequest req, List<int> cuerpo) async {
  final uri = req.uri;
  final pathQuery =
      '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
  final evento = eventoNip98SinFirma(
    header: req.headers.value('authorization'),
    metodo: req.method,
    urls: urlsNip98(
        req.headers.value('host') ?? '', pathQuery, sesion.urlPublica),
    cuerpo: cuerpo,
    ahora: DateTime.now().millisecondsSinceEpoch ~/ 1000,
  );
  if (evento == null || !_esAdmin(sesion, evento.pubkey)) {
    return (pubkey: null, saturado: false);
  }
  final firma =
      sesion.poolVerificacion.verificar(evento.pubkey, evento.id, evento.sig);
  if (firma == null) return (pubkey: null, saturado: true);
  final resultado = await firma;
  return (
    pubkey: resultado == ResultadoFirma.valida ? evento.pubkey : null,
    saturado: false
  );
}

/// Handles one NIP-86 management request: reads the body under
/// the configured size cap (413 when it is exceeded), requires
/// a NIP-98 token signed by an admin (401 otherwise, 429 when
/// the signature-verification pool is saturated), then runs the
/// JSON-RPC method named in the body against the relay's
/// management state and answers `{"result": ..., "error": ...}`
/// as JSON. Unknown methods and bad parameters answer 400.
Future<void> alRpc(Sesion sesion, HttpRequest req) async {
  void responder(int estado, Object? result, String? error) {
    req.response
      ..statusCode = estado
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'result': result, 'error': error}));
    req.response.close();
  }

  // Tope de cuerpo ANTES de autenticar (el payload NIP-98 se
  // hashea sobre el cuerpo, así que hay que leerlo para
  // autorizar): sin tope, un POST sin auth de 32 MiB se acumulaba
  // entero en memoria y recién ahí daba 401 — medido con banco
  // Python: 2.238 ms y RSS del relay 259 -> 758 MB (+499 MB por
  // 32 MiB, la lista de enteros caja cada byte). Un pedido RPC
  // legítimo (método + params cortos) entra sobrado en el mismo
  // maxMensaje del WS. Con Content-Length declarado se rechaza
  // sin leer un byte; en chunked se corta al pasar el tope.
  // Responder 413 cerrando con el cliente todavia mandando el
  // cuerpo resetea la conexion (en Windows el cliente no llega
  // a leer el 413: HttpException connection closed). Se drena
  // y descarta el resto con tope y timeout antes de responder:
  // el cliente honesto que se paso un poco recibe su 413, y el
  // que manda infinito se corta al llegar al tope de drenaje.
  Future<void> rechazar413(Stream<List<int>> resto) async {
    var drenado = 0;
    final topeDrenaje = sesion.config.maxMensaje * 4;
    try {
      await for (final trozo in resto.timeout(const Duration(seconds: 5))) {
        drenado += trozo.length;
        if (drenado > topeDrenaje) break;
      }
    } catch (_) {
      // Timeout o cliente que corto: se responde igual.
    }
    responder(413, null,
        'error: cuerpo RPC supera ${sesion.config.maxMensaje} bytes');
  }

  if (req.contentLength > sesion.config.maxMensaje) {
    await rechazar413(req);
    return;
  }
  final cuerpo = <int>[];
  var excedido = false;
  var drenado = 0;
  try {
    await for (final trozo in req.timeout(const Duration(seconds: 5))) {
      if (excedido) {
        // Mismo drenaje acotado que rechazar413, sin volver a
        // escuchar el stream (es de una sola suscripcion).
        drenado += trozo.length;
        if (drenado > sesion.config.maxMensaje * 4) break;
        continue;
      }
      if (cuerpo.length + trozo.length > sesion.config.maxMensaje) {
        excedido = true;
        continue;
      }
      cuerpo.addAll(trozo);
    }
  } catch (_) {
    if (!excedido) rethrow;
  }
  if (excedido) {
    responder(413, null,
        'error: cuerpo RPC supera ${sesion.config.maxMensaje} bytes');
    return;
  }

  final autorizacion = await _autorizado(sesion, req, cuerpo);
  if (autorizacion.saturado) {
    responder(429, null, 'rate-limited: cola de verificación llena, reintentá');
    return;
  }
  if (autorizacion.pubkey == null) {
    responder(401, null, 'unauthorized: se requiere NIP-98 de un admin');
    return;
  }
  dynamic pedido;
  try {
    pedido = jsonDecodeAcotado(utf8.decode(cuerpo));
  } catch (_) {
    responder(400, null, 'error: JSON inválido');
    return;
  }
  final metodo = pedido is Map ? pedido['method'] : null;
  final params = pedido is Map && pedido['params'] is List
      ? pedido['params'] as List
      : const [];
  String p(int i) => i < params.length ? '${params[i]}' : '';
  final g = sesion.gestion;
  try {
    final Object? result = switch (metodo) {
      'supportedmethods' => metodos86,
      'banpubkey' => _lista(g, 'banpubkey', p(0), p(1), quitar: 'allowpubkey'),
      'unbanpubkey' => _quitar(g, 'banpubkey', p(0)),
      'listbannedpubkeys' => g.listar('banpubkey', 'pubkey'),
      'allowpubkey' =>
        _lista(g, 'allowpubkey', p(0), p(1), quitar: 'banpubkey'),
      'unallowpubkey' => _quitar(g, 'allowpubkey', p(0)),
      'listallowedpubkeys' => g.listar('allowpubkey', 'pubkey'),
      'createrole' || 'editrole' => _rol(sesion, params),
      'deleterole' => _borrarRol(g, p(0)),
      'assignrole' => _asignar(sesion, p(0), p(1)),
      'unassignrole' => _asignar(sesion, p(0), null),
      'listclaims' => g.claims(),
      'createclaim' => _claim(g, params),
      'deleteclaim' => _borrarClaim(g, p(0)),
      'listeventsneedingmoderation' => const [],
      'allowevent' => _lista(g, 'allowevent', p(0), p(1), quitar: 'banevent'),
      'unallowevent' => _quitar(g, 'allowevent', p(0)),
      'banevent' => _banevent(sesion, p(0), p(1)),
      'unbanevent' => _quitar(g, 'banevent', p(0)),
      'listbannedevents' => g.listar('banevent', 'id'),
      'listallowedevents' => g.listar('allowevent', 'id'),
      'changerelayname' => _info(g, 'name', p(0)),
      'changerelaydescription' => _info(g, 'description', p(0)),
      'changerelayicon' => _info(g, 'icon', p(0)),
      'allowkind' => _kind(g, 'allowkind', params, quitar: 'disallowkind'),
      'disallowkind' => _kind(g, 'disallowkind', params, quitar: 'allowkind'),
      'listallowedkinds' => [
          for (final k in g.claves('allowkind')) int.parse(k)
        ],
      'listdisallowedkinds' => [
          for (final k in g.claves('disallowkind')) int.parse(k)
        ],
      'blockip' => _lista(g, 'blockip', p(0), p(1)),
      'unblockip' => _quitar(g, 'blockip', p(0)),
      'listblockedips' => g.listar('blockip', 'ip'),
      _ => throw ArgumentError('método no soportado: $metodo'),
    };
    responder(200, result, null);
  } catch (e) {
    responder(400, null, 'error: $e');
  }
}

bool _lista(dynamic g, String tipo, String clave, String razon,
    {String? quitar}) {
  if (clave.isEmpty) throw ArgumentError('falta clave');
  g.poner(tipo, clave, razon);
  if (quitar != null) g.quitar(quitar, clave);
  return true;
}

bool _quitar(dynamic g, String tipo, String clave) {
  g.quitar(tipo, clave);
  return true;
}

bool _info(dynamic g, String clave, String valor) {
  g.ponerInfo(clave, valor);
  return true;
}

bool _kind(dynamic g, String tipo, List params, {String? quitar}) {
  final kind = params.isEmpty ? null : (params[0] as num?)?.toInt();
  if (kind == null || kind < 0 || kind > 65535) {
    throw ArgumentError('kind inválido');
  }
  return _lista(g, tipo, '$kind', '', quitar: quitar);
}

bool _banevent(Sesion sesion, String id, String razon) {
  _lista(sesion.gestion, 'banevent', id, razon, quitar: 'allowevent');
  sesion.almacen.db.execute('DELETE FROM event_tags WHERE event_id = ?', [id]);
  sesion.almacen.db.execute('DELETE FROM events WHERE id = ?', [id]);
  // Si era moderación/metadata de un grupo, el estado cacheado
  // (y el de grupos ocultos) quedó viejo.
  invalidarCacheGrupo(sesion);
  return true;
}

bool _rol(Sesion sesion, List params) {
  String? s(int i) =>
      i < params.length && params[i] != null ? '${params[i]}' : null;
  int? n(int i) => i < params.length ? (params[i] as num?)?.toInt() : null;
  final id = s(0);
  if (id == null || id.isEmpty) throw ArgumentError('falta id de rol');
  sesion.gestion.guardarRol(id, s(1), s(2), n(3), n(4));
  publicarRol(sesion, id, s(1), s(2), n(3), n(4));
  return true;
}

bool _borrarRol(dynamic g, String id) {
  g.borrarRol(id);
  return true;
}

bool _asignar(Sesion sesion, String pubkey, String? rol) {
  final g = sesion.gestion;
  if (rol != null && !g.rolExiste(rol)) throw ArgumentError('rol inexistente');
  g.asignarRol(pubkey, rol);
  publicarMiembros(sesion); // el rol se ve en la lista 13534
  return true;
}

bool _claim(dynamic g, List params) {
  var claim = params.isEmpty ? '' : '${params[0]}';
  if (claim.isEmpty) {
    final rnd = Random.secure();
    claim = List.generate(
        16, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
  g.crearClaim(claim);
  return true;
}

bool _borrarClaim(dynamic g, String claim) {
  g.borrarClaim(claim);
  return true;
}
