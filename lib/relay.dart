/// Servidor del relay: HTTP (info NIP-11) + WebSocket, despacha
/// cada mensaje a su handler. Nada más.
///
/// The relay server: HTTP (NIP-11 information) plus
/// WebSocket, dispatching each message to its handler.
/// Nothing else.
library;

import 'dart:convert';
import 'dart:io';

import 'sqlite_store.dart';
import 'conexion_ws.dart';
import 'identity.dart';
import 'nips_soportados.dart';
import 'publicacion_relay.dart';
import 'limites.dart';
import 'relay_config.dart';
import 'gestion_rpc.dart';
import 'client_ip.dart';
import 'handlers/auth_handler.dart';
import 'handlers/close_handler.dart';
import 'handlers/count_handler.dart';
import 'handlers/event_handler.dart';
import 'handlers/neg_handler.dart';
import 'handlers/req_handler.dart';
import 'sesion.dart';

/// The relay server: HTTP (NIP-11 information document
/// and NIP-86 management RPC) plus WebSocket, dispatching
/// each message to its handler. Embed it as shown in
/// `example/main.dart`, or run the `ndart` executable.
class RelayNostr {
  /// Creates a relay over the SQLite store [almacen].
  ///
  /// [identidad] is the relay's own key pair (only its
  /// public key is exposed, in the NIP-11 document);
  /// [admins] are extra NIP-86 administrator public keys;
  /// [publicUrl] is the public `ws://` or `wss://` address
  /// used by NIP-62/86/98; [dificultadMinimaPow] is the
  /// minimum NIP-13 proof-of-work difficulty required from
  /// each EVENT. The remaining caps ([topeConexionesPorIp],
  /// [topeConexiones], [trabajadoresVerificacion],
  /// [colaVerificacion], [topeColaSalida], the HTTP and
  /// upgrade rate limits, [topeClaimsPendientes],
  /// [topeRegistrosNeg] and [topeCadenaEventos]) override
  /// [config] when given; without [config] the process-wide
  /// configuration loaded from `relay.toml` is used.
  /// [intervaloPing] and [idleHttp] tune the WebSocket ping
  /// and the HTTP idle timeout.
  RelayNostr(SqliteStore almacen,
      {this.identidad,
      Set<String>? admins,
      String? publicUrl,
      int? dificultadMinimaPow,
      int? topeConexionesPorIp,
      int? topeConexiones,
      int? trabajadoresVerificacion,
      int colaVerificacion = maxColaVerificacion,
      RelayConfig? config,
      int? topeColaSalida,
      int rafagaHttp = rafagaHttpPorIp,
      int httpPorSegundo = httpPorIpPorSegundo,
      int rafagaUpgrade = rafagaUpgradePorIp,
      int upgradePorSegundo = upgradesPorIpPorSegundo,
      int topeClaimsPendientes = maxClaimsPendientes,
      int topeRegistrosNeg = maxRegistrosNegPorConexion,
      int topeCadenaEventos = maxCadenaEventos,
      this.intervaloPing = intervaloPingWs,
      this.idleHttp = intervaloIdleHttp})
      : sesion = Sesion(almacen,
            identidad: identidad,
            admins: admins,
            publicUrl: publicUrl,
            dificultadMinimaPow: dificultadMinimaPow,
            topeConexionesPorIp: topeConexionesPorIp,
            topeConexiones: topeConexiones,
            trabajadoresVerificacion: trabajadoresVerificacion,
            colaVerificacion: colaVerificacion,
            config: config,
            topeColaSalida: topeColaSalida,
            rafagaHttp: rafagaHttp,
            httpPorSegundo: httpPorSegundo,
            rafagaUpgrade: rafagaUpgrade,
            upgradePorSegundo: upgradePorSegundo,
            topeClaimsPendientes: topeClaimsPendientes,
            topeRegistrosNeg: topeRegistrosNeg,
            topeCadenaEventos: topeCadenaEventos),
        publicacion = PublicacionRelay(
            (config ?? RelayConfig.current).copyWith(publicUrl: publicUrl),
            identidad);

  /// Shared relay state: connected clients, subscriptions,
  /// limits, management state and the verification pool.
  final Sesion sesion;

  /// Publicación propia NIP-65/66: apagada salvo
  /// [publication] auto_push = true en relay.toml.
  ///
  /// The relay's own NIP-65/66 announcements: off unless
  /// [publication] auto_push = true in relay.toml.
  final PublicacionRelay publicacion;

  /// Ping WS para cortar conexiones muertas (ver limites.dart).
  ///
  /// WebSocket ping interval used to drop dead connections
  /// (see limites.dart).
  final Duration intervaloPing;

  /// Idle HTTP para cortar slowloris (ver limites.dart).
  ///
  /// HTTP idle timeout used to cut slowloris connections
  /// (see limites.dart).
  final Duration idleHttp;

  /// Identidad propia del relay; solo su pública se expone (NIP-11).
  ///
  /// The relay's own identity; only its public key is
  /// exposed (NIP-11).
  final RelayIdentity? identidad;
  HttpServer? _servidor;

  /// The TCP port the server is bound to. Only valid after
  /// [escuchar] has completed; with port 0 this is the port
  /// the operating system assigned.
  int get puerto => _servidor!.port;

  /// Starts listening on [host]:[puerto] (defaults
  /// `127.0.0.1:7777`; pass `0.0.0.0` to accept clients
  /// from other machines, and port 0 to let the operating
  /// system pick a free port, readable from [puerto]).
  ///
  /// The signature-verification pool is started first, and
  /// the NIP-65/66 self-announcement only starts when
  /// auto_push is enabled in the configuration.
  Future<void> escuchar({int puerto = 7777, String host = '127.0.0.1'}) async {
    // Pool de verificación listo (isolates levantados y
    // calentados) antes de aceptar clientes; si no puede, el
    // pool cae a verificación local y se escucha igual.
    await sesion.poolVerificacion.arrancar();
    _servidor = await HttpServer.bind(host, puerto);
    // Slowloris: sin esto dart:io deja la conexión a medio abrir
    // hasta 2 x 120 s (ver limites.dart).
    _servidor!.idleTimeout = idleHttp;
    _servidor!.listen(_alPedido);
    // NIP-65/66 propios: solo si auto_push = true en el TOML.
    publicacion.iniciar();
  }

  /// Stops the relay: halts the self-announcement, closes
  /// every client connection, closes the HTTP server and
  /// shuts the verification pool down cleanly.
  Future<void> detener() async {
    publicacion.detener();
    await Future.wait([
      for (final ws in sesion.clientes.keys.toList()) sesion.cerrarConexion(ws),
    ]);
    await _servidor?.close(force: true);
    // Apagado limpio del pool: espera lo en vuelo y mata los
    // isolates de verificación.
    await sesion.poolVerificacion.close();
  }

  Future<void> _alPedido(HttpRequest solicitud) async {
    // NIP-86: IP bloqueada no entra ni por HTTP ni por WS.
    // Detrás de Caddy local la IP TCP es siempre 127.0.0.1 y
    // los límites por IP se compartirían entre todos los
    // visitantes: clientIp toma la IP real de
    // X-Forwarded-For solo si quien conecta es loopback.
    final ip = clientIp(solicitud.connectionInfo?.remoteAddress.address,
        solicitud.headers.value('x-forwarded-for'));
    if (sesion.gestion.tiene('blockip', ip)) {
      solicitud.response.statusCode = 403;
      await solicitud.response.close();
      return;
    }
    // Rate limit HTTP por IP (info NIP-11 y RPC NIP-86): sin él
    // inundar GET/POST competía por el hilo principal sin tope
    // (ver limites.dart). El upgrade WS no pasa por acá: tiene
    // su propio ritmo por IP/global más abajo, con ráfaga
    // mayor que el cupo concurrente para que reconectar en
    // ráfaga siga siendo legítimo. Se rechaza antes de leer
    // cuerpo o codificar.
    if (!WebSocketTransformer.isUpgradeRequest(solicitud) &&
        !sesion.permitirHttp(ip)) {
      solicitud.response.statusCode = 429;
      solicitud.response.headers.set('Retry-After', '1');
      // Sin keep-alive: si la conexión quedara viva, inundar
      // seguiría costando un parseo HTTP + respuesta por pedido
      // en el hilo principal aunque ya no se sirva nada útil
      // (banco/bench_nip11_http.py: 10.307 rechazos en 3 s por
      // las mismas 8 conexiones). Cerrando, cada reintento paga
      // conexión nueva y el honesto que se pasó de ráfaga
      // reconecta cuando vence el Retry-After.
      solicitud.response.persistentConnection = false;
      await solicitud.response.close();
      return;
    }
    // NIP-86: JSON-RPC de gestión en la misma URI.
    if (solicitud.method == 'POST' &&
        (solicitud.headers.contentType?.mimeType ==
            'application/nostr+json+rpc')) {
      await alRpc(sesion, solicitud);
      return;
    }
    if (!WebSocketTransformer.isUpgradeRequest(solicitud)) {
      solicitud.response
        ..headers.contentType = ContentType.json
        // NIP-11: CORS para que cualquier cliente lea la info.
        ..headers.set('Access-Control-Allow-Origin', '*')
        ..headers.set('Access-Control-Allow-Headers', 'Accept, Content-Type')
        ..headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS')
        ..write(jsonEncode({
          'name': sesion.gestion.info('name') ?? sesion.config.name,
          'description':
              sesion.gestion.info('description') ?? sesion.config.description,
          // NIP-11: la lista vive en nips_soportados.dart
          // (extensiones con letra aparte; 19/21/27/44 son
          // librerías del proyecto; 65/66 se sirven siempre y
          // la publicación propia solo con auto_push = true).
          'supported_nips': nipsSoportados,
          'supported_nip_extensions': extensionesNipSoportadas,
          'limitation': {
            'max_message_length': sesion.config.maxMessage,
            'max_subscriptions': sesion.config.maxSubscriptions,
            'max_filters': sesion.config.maxFilters,
            'max_limit': sesion.config.maxLimit,
            'max_event_tags': sesion.config.maxTags,
            // NIP-11/NIP-13: 0 = no se exige prueba de trabajo.
            'min_pow_difficulty': sesion.dificultadMinimaPow,
            // NIP-11: adelanto máximo de created_at en segundos
            // sobre el reloj del relay (ver limites.dart).
            'created_at_upper_limit': maxAdelantoCreatedAtSegundos,
          },
          if (identidad != null) 'pubkey': identidad!.publicKey,
          if (identidad != null) 'self': identidad!.publicKey,
          // Icono/banner/contact: NIP-86 en runtime pisa al
          // TOML; sin ninguno de los dos, no se declara.
          if ((sesion.gestion.info('icon') ?? sesion.config.iconUrl) != null)
            'icon': sesion.gestion.info('icon') ?? sesion.config.iconUrl,
          if (sesion.config.bannerUrl != null)
            'banner': sesion.config.bannerUrl,
          if (sesion.config.contact != null) 'contact': sesion.config.contact,
          'software': sesion.config.software,
          'version': sesion.config.version,
        }));
      await solicitud.response.close();
      return;
    }
    // Ritmo de upgrades por IP y global (ver limites.dart): el
    // tope de concurrentes no acota el churn conectar/cerrar.
    // Antes de reservar cupo: un rechazo por ritmo no ocupa
    // lugar ni paga el handshake.
    final connectionIp = ip;
    // Enfriamiento tras abuso (config reconnect_wait_seconds):
    // la IP desconectada por cola llena/exceso/rate sostenido
    // espera; la que cerró normal nunca entra acá.
    final espera = sesion.esperaReconexionSegundos(connectionIp);
    if (espera > 0) {
      solicitud.response.statusCode = 429;
      solicitud.response.headers.set('Retry-After', '$espera');
      solicitud.response.persistentConnection = false;
      await solicitud.response.close();
      return;
    }
    if (!sesion.permitirUpgrade(connectionIp)) {
      solicitud.response.statusCode = 429;
      solicitud.response.headers.set('Retry-After', '1');
      solicitud.response.persistentConnection = false;
      await solicitud.response.close();
      return;
    }
    // Tope de conexiones por IP y total (ver limites.dart):
    // reservar antes del upgrade, 429 sin gastar el handshake.
    if (!sesion.reservarConexion(connectionIp)) {
      // Exceso de conexiones = abuso: enfría la IP.
      sesion.marcarAbusoIp(connectionIp);
      solicitud.response.statusCode = 429;
      await solicitud.response.close();
      return;
    }
    // Framing propio con tope de ensamblado (conexion_ws.dart):
    // dart:io entregaba el mensaje ya ensamblado sin límite, así
    // que frames de continuación sin FIN acumulaban en memoria
    // antes de que maxMessage pudiera rechazar nada (30 MiB sin
    // FIN, RSS +40 MiB, banco/bench_fragmentos_ws.py), y con
    // permessage-deflate un frame de 65 KB inflaba 64 MB
    // (banco/deflate.py). Acá no se negocia extensión alguna y
    // el tope en bytes (3x maxMessage, ver conexion_ws.dart) se
    // decide en la cabecera del frame: 1009 sin leer el payload.
    ConexionWs? ws;
    try {
      ws = await ConexionWs.aceptar(solicitud,
          maxBytesMensaje: sesion.config.maxMessage * 3,
          intervaloPing: intervaloPing);
    } catch (_) {
      sesion.liberarReserva(connectionIp);
      rethrow;
    }
    if (ws == null) {
      sesion.liberarReserva(connectionIp);
      return;
    }
    final conexion = ws;
    sesion.registrar(conexion, connectionIp);
    // Ping periódico dentro de la conexión: sin pong en el
    // intervalo destruye el socket y onDone libera cupo y
    // suscripciones (ver limites.dart).
    conexion.mensajes.listen(
      (datos) => _alMensaje(conexion, datos),
      onDone: () => sesion.olvidar(conexion),
      onError: (_) => sesion.olvidar(conexion),
    );
  }

  void _alMensaje(ConexionWs ws, dynamic datos) {
    // Conexión cortada por cola de salida saturada (o ya
    // olvidada) cuyo socket todavía no murió: no se atiende.
    if (!sesion.clientes.containsKey(ws)) return;
    // Rate limit antes de todo: inundar no debe costar ni el
    // parseo JSON (ver limites.dart, medido 926 ms de espera
    // para un usuario normal sin este tope).
    if (!sesion.permitirMensaje(ws)) {
      // Avisar como mucho 1 vez/s: un NOTICE por rechazo dejaba
      // que la inundación forzara 19.929 envíos con 20.000
      // mensajes (ver limites.dart); el resto cae en silencio.
      if (sesion.debeAvisarRateLimit(ws)) {
        sesion.enviarTexto(ws, textoAvisoRateLimit);
      }
      // Rate-limit sostenido = abuso: cortar y enfriar la IP.
      if (sesion.registrarRechazoRate(ws)) {
        sesion.olvidar(ws);
        ws.close(1008, 'rate-limit sostenido').ignore();
      }
      return;
    }
    // Tope antes de parsear: un mensaje gigante no debe costar
    // JSON + hash + Schnorr + SQLite (ver limites.dart).
    if (datos is! String || datos.length > sesion.config.maxMessage) {
      sesion.enviar(ws, [
        'NOTICE',
        'error: mensaje demasiado grande o no es texto '
            '(máximo ${sesion.config.maxMessage} caracteres)'
      ]);
      return;
    }
    // Profundidad antes de parsear: 60.000 niveles en 128 KiB
    // costaban ~30 ms de jsonDecode en el hilo principal por
    // mensaje (ver limites.dart, maxProfundidadJson).
    if (jsonDemasiadoProfundo(datos)) {
      sesion.enviar(ws,
          ['NOTICE', 'error: JSON anidado más de $maxProfundidadJson niveles']);
      return;
    }
    dynamic mensaje;
    try {
      mensaje = jsonDecode(datos);
    } catch (_) {
      sesion.enviar(ws, ['NOTICE', 'error: JSON inválido']);
      return;
    }
    if (mensaje is! List || mensaje.isEmpty) {
      sesion.enviar(ws, ['NOTICE', 'error: mensaje no es una lista']);
      return;
    }
    switch (mensaje[0]) {
      case 'EVENT':
        handleEvent(sesion, ws, mensaje);
      case 'REQ':
        handleReq(sesion, ws, mensaje);
      case 'CLOSE':
        handleClose(sesion, ws, mensaje);
      case 'COUNT':
        handleCount(sesion, ws, mensaje);
      case 'AUTH':
        handleAuth(sesion, ws, mensaje);
      case 'NEG-OPEN':
        handleNegOpen(sesion, ws, mensaje);
      case 'NEG-MSG':
        handleNegMsg(sesion, ws, mensaje);
      case 'NEG-CLOSE':
        handleNegClose(sesion, ws, mensaje);
      default:
        // Sin eco gigante: el tipo puede ser un string de
        // 100 KB o una estructura que al interpolarla se
        // expande entera (ver limites.dart, ecoAcotado).
        final tipo = mensaje[0];
        sesion.enviar(ws, [
          'NOTICE',
          'error: tipo desconocido '
              '${tipo is String ? ecoAcotado(tipo) : tipo.runtimeType}'
        ]);
    }
  }
}
