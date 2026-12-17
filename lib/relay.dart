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
import 'ws_connection.dart';
import 'identity.dart';
import 'supported_nips.dart';
import 'relay_publication.dart';
import 'limits.dart';
import 'relay_config.dart';
import 'management_rpc.dart';
import 'client_ip.dart';
import 'handlers/auth_handler.dart';
import 'handlers/close_handler.dart';
import 'handlers/count_handler.dart';
import 'handlers/event_handler.dart';
import 'handlers/neg_handler.dart';
import 'handlers/req_handler.dart';
import 'session.dart';

/// The relay server: HTTP (NIP-11 information document
/// and NIP-86 management RPC) plus WebSocket, dispatching
/// each message to its handler. Embed it as shown in
/// `example/main.dart`, or run the `ndart` executable.
class RelayNostr {
  /// Creates a relay over the SQLite store [almacen].
  ///
  /// [identity] is the relay's own key pair (only its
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
      {this.identity,
      Set<String>? admins,
      String? publicUrl,
      int? dificultadMinimaPow,
      int? topeConexionesPorIp,
      int? topeConexiones,
      int? trabajadoresVerificacion,
      int colaVerificacion = maxVerificationQueue,
      RelayConfig? config,
      int? topeColaSalida,
      int rafagaHttp = httpBurstPerIp,
      int httpPorSegundo = httpPerIpPerSecond,
      int rafagaUpgrade = upgradeBurstPerIp,
      int upgradePorSegundo = upgradesPerIpPerSecond,
      int topeClaimsPendientes = maxPendingClaims,
      int topeRegistrosNeg = maxNegRecordsPerConnection,
      int topeCadenaEventos = maxEventChain,
      this.intervaloPing = wsPingInterval,
      this.idleHttp = httpIdleInterval})
      : session = Session(almacen,
            identity: identity,
            admins: admins,
            publicUrl: publicUrl,
            minPowDifficulty: dificultadMinimaPow,
            connectionsPerIpCap: topeConexionesPorIp,
            connectionsCap: topeConexiones,
            verificationWorkers: trabajadoresVerificacion,
            verificationQueueCap: colaVerificacion,
            config: config,
            outputQueueCap: topeColaSalida,
            httpBurst: rafagaHttp,
            httpPerSecond: httpPorSegundo,
            upgradeBurst: rafagaUpgrade,
            upgradesPerSecond: upgradePorSegundo,
            pendingClaimsCap: topeClaimsPendientes,
            negRecordsCap: topeRegistrosNeg,
            eventChainCap: topeCadenaEventos),
        publicacion = RelayPublication(
            (config ?? RelayConfig.current).copyWith(publicUrl: publicUrl),
            identity);

  /// Shared relay state: connected clients, subscriptions,
  /// limits, management state and the verification pool.
  final Session session;

  /// Publicación propia NIP-65/66: apagada salvo
  /// [publication] auto_push = true en relay.toml.
  ///
  /// The relay's own NIP-65/66 announcements: off unless
  /// [publication] auto_push = true in relay.toml.
  final RelayPublication publicacion;

  /// Ping WS para cortar conexiones muertas (ver limits.dart).
  ///
  /// WebSocket ping interval used to drop dead connections
  /// (see limits.dart).
  final Duration intervaloPing;

  /// Idle HTTP para cortar slowloris (ver limits.dart).
  ///
  /// HTTP idle timeout used to cut slowloris connections
  /// (see limits.dart).
  final Duration idleHttp;

  /// Identidad propia del relay; solo su pública se expone (NIP-11).
  ///
  /// The relay's own identity; only its public key is
  /// exposed (NIP-11).
  final RelayIdentity? identity;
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
    await session.verificationPool.start();
    _servidor = await HttpServer.bind(host, puerto);
    // Slowloris: sin esto dart:io deja la conexión a medio abrir
    // hasta 2 x 120 s (ver limits.dart).
    _servidor!.idleTimeout = idleHttp;
    _servidor!.listen(_alPedido);
    // NIP-65/66 propios: solo si auto_push = true en el TOML.
    publicacion.start();
  }

  /// Stops the relay: halts the self-announcement, closes
  /// every client connection, closes the HTTP server and
  /// shuts the verification pool down cleanly.
  Future<void> detener() async {
    publicacion.stop();
    await Future.wait([
      for (final ws in session.clients.keys.toList())
        session.closeConnection(ws),
    ]);
    await _servidor?.close(force: true);
    // Apagado limpio del pool: espera lo en vuelo y mata los
    // isolates de verificación.
    await session.verificationPool.close();
  }

  Future<void> _alPedido(HttpRequest solicitud) async {
    // NIP-86: IP bloqueada no entra ni por HTTP ni por WS.
    // Detrás de Caddy local la IP TCP es siempre 127.0.0.1 y
    // los límites por IP se compartirían entre todos los
    // visitantes: clientIp toma la IP real de
    // X-Forwarded-For solo si quien conecta es loopback.
    final ip = clientIp(solicitud.connectionInfo?.remoteAddress.address,
        solicitud.headers.value('x-forwarded-for'));
    if (session.management.has('blockip', ip)) {
      solicitud.response.statusCode = 403;
      await solicitud.response.close();
      return;
    }
    // Rate limit HTTP por IP (info NIP-11 y RPC NIP-86): sin él
    // inundar GET/POST competía por el hilo principal sin tope
    // (ver limits.dart). El upgrade WS no pasa por acá: tiene
    // su propio ritmo por IP/global más abajo, con ráfaga
    // mayor que el cupo concurrente para que reconectar en
    // ráfaga siga siendo legítimo. Se rechaza antes de leer
    // cuerpo o codificar.
    if (!WebSocketTransformer.isUpgradeRequest(solicitud) &&
        !session.allowHttp(ip)) {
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
      await handleRpc(session, solicitud);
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
          'name': session.management.info('name') ?? session.config.name,
          'description': session.management.info('description') ??
              session.config.description,
          // NIP-11: la lista vive en supported_nips.dart
          // (extensiones con letra aparte; 19/21/27/44 son
          // librerías del proyecto; 65/66 se sirven siempre y
          // la publicación propia solo con auto_push = true).
          'supported_nips': supportedNips,
          'supported_nip_extensions': supportedNipExtensions,
          'limitation': {
            'max_message_length': session.config.maxMessage,
            'max_subscriptions': session.config.maxSubscriptions,
            'max_filters': session.config.maxFilters,
            'max_limit': session.config.maxLimit,
            'max_event_tags': session.config.maxTags,
            // NIP-11/NIP-13: 0 = no se exige prueba de trabajo.
            'min_pow_difficulty': session.minPowDifficulty,
            // NIP-11: adelanto máximo de created_at en segundos
            // sobre el reloj del relay (ver limits.dart).
            'created_at_upper_limit': maxCreatedAtLeadSeconds,
          },
          if (identity != null) 'pubkey': identity!.publicKey,
          if (identity != null) 'self': identity!.publicKey,
          // Icono/banner/contact: NIP-86 en runtime pisa al
          // TOML; sin ninguno de los dos, no se declara.
          if ((session.management.info('icon') ?? session.config.iconUrl) !=
              null)
            'icon': session.management.info('icon') ?? session.config.iconUrl,
          if (session.config.bannerUrl != null)
            'banner': session.config.bannerUrl,
          if (session.config.contact != null) 'contact': session.config.contact,
          'software': session.config.software,
          'version': session.config.version,
        }));
      await solicitud.response.close();
      return;
    }
    // Ritmo de upgrades por IP y global (ver limits.dart): el
    // tope de concurrentes no acota el churn conectar/cerrar.
    // Antes de reservar cupo: un rechazo por ritmo no ocupa
    // lugar ni paga el handshake.
    final connectionIp = ip;
    // Enfriamiento tras abuso (config reconnect_wait_seconds):
    // la IP desconectada por cola llena/exceso/rate sostenido
    // espera; la que cerró normal nunca entra acá.
    final espera = session.reconnectWaitSeconds(connectionIp);
    if (espera > 0) {
      solicitud.response.statusCode = 429;
      solicitud.response.headers.set('Retry-After', '$espera');
      solicitud.response.persistentConnection = false;
      await solicitud.response.close();
      return;
    }
    if (!session.allowUpgrade(connectionIp)) {
      solicitud.response.statusCode = 429;
      solicitud.response.headers.set('Retry-After', '1');
      solicitud.response.persistentConnection = false;
      await solicitud.response.close();
      return;
    }
    // Tope de conexiones por IP y total (ver limits.dart):
    // reservar antes del upgrade, 429 sin gastar el handshake.
    if (!session.reserveConnection(connectionIp)) {
      // Exceso de conexiones = abuso: enfría la IP.
      session.markIpAbuse(connectionIp);
      solicitud.response.statusCode = 429;
      await solicitud.response.close();
      return;
    }
    // Framing propio con tope de ensamblado (ws_connection.dart):
    // dart:io entregaba el mensaje ya ensamblado sin límite, así
    // que frames de continuación sin FIN acumulaban en memoria
    // antes de que maxMessage pudiera rechazar nada (30 MiB sin
    // FIN, RSS +40 MiB, banco/bench_fragmentos_ws.py), y con
    // permessage-deflate un frame de 65 KB inflaba 64 MB
    // (banco/deflate.py). Acá no se negocia extensión alguna y
    // el tope en bytes (3x maxMessage, ver ws_connection.dart) se
    // decide en la cabecera del frame: 1009 sin leer el payload.
    WsConnection? ws;
    try {
      ws = await WsConnection.accept(solicitud,
          maxMessageBytes: session.config.maxMessage * 3,
          pingInterval: intervaloPing);
    } catch (_) {
      session.releaseReservation(connectionIp);
      rethrow;
    }
    if (ws == null) {
      session.releaseReservation(connectionIp);
      return;
    }
    final conexion = ws;
    session.register(conexion, connectionIp);
    // Ping periódico dentro de la conexión: sin pong en el
    // intervalo destruye el socket y onDone libera cupo y
    // suscripciones (ver limits.dart).
    conexion.messages.listen(
      (datos) => _alMensaje(conexion, datos),
      onDone: () => session.forget(conexion),
      onError: (_) => session.forget(conexion),
    );
  }

  void _alMensaje(WsConnection ws, dynamic datos) {
    // Conexión cortada por cola de salida saturada (o ya
    // olvidada) cuyo socket todavía no murió: no se atiende.
    if (!session.clients.containsKey(ws)) return;
    // Rate limit antes de todo: inundar no debe costar ni el
    // parseo JSON (ver limits.dart, medido 926 ms de espera
    // para un usuario normal sin este tope).
    if (!session.allowMessage(ws)) {
      // Avisar como mucho 1 vez/s: un NOTICE por rechazo dejaba
      // que la inundación forzara 19.929 envíos con 20.000
      // mensajes (ver limits.dart); el resto cae en silencio.
      if (session.shouldWarnRateLimit(ws)) {
        session.sendText(ws, rateLimitNoticeText);
      }
      // Rate-limit sostenido = abuso: cortar y enfriar la IP.
      if (session.recordRateRejection(ws)) {
        session.forget(ws);
        ws.close(1008, 'rate-limit sostenido').ignore();
      }
      return;
    }
    // Tope antes de parsear: un mensaje gigante no debe costar
    // JSON + hash + Schnorr + SQLite (ver limits.dart).
    if (datos is! String || datos.length > session.config.maxMessage) {
      session.send(ws, [
        'NOTICE',
        'error: mensaje demasiado grande o no es texto '
            '(máximo ${session.config.maxMessage} caracteres)'
      ]);
      return;
    }
    // Profundidad antes de parsear: 60.000 niveles en 128 KiB
    // costaban ~30 ms de jsonDecode en el hilo principal por
    // mensaje (ver limits.dart, maxJsonDepth).
    if (jsonTooDeep(datos)) {
      session.send(
          ws, ['NOTICE', 'error: JSON anidado más de $maxJsonDepth niveles']);
      return;
    }
    dynamic mensaje;
    try {
      mensaje = jsonDecode(datos);
    } catch (_) {
      session.send(ws, ['NOTICE', 'error: JSON inválido']);
      return;
    }
    if (mensaje is! List || mensaje.isEmpty) {
      session.send(ws, ['NOTICE', 'error: mensaje no es una lista']);
      return;
    }
    switch (mensaje[0]) {
      case 'EVENT':
        handleEvent(session, ws, mensaje);
      case 'REQ':
        handleReq(session, ws, mensaje);
      case 'CLOSE':
        handleClose(session, ws, mensaje);
      case 'COUNT':
        handleCount(session, ws, mensaje);
      case 'AUTH':
        handleAuth(session, ws, mensaje);
      case 'NEG-OPEN':
        handleNegOpen(session, ws, mensaje);
      case 'NEG-MSG':
        handleNegMsg(session, ws, mensaje);
      case 'NEG-CLOSE':
        handleNegClose(session, ws, mensaje);
      default:
        // Sin eco gigante: el tipo puede ser un string de
        // 100 KB o una estructura que al interpolarla se
        // expande entera (ver limits.dart, boundedEcho).
        final tipo = mensaje[0];
        session.send(ws, [
          'NOTICE',
          'error: tipo desconocido '
              '${tipo is String ? boundedEcho(tipo) : tipo.runtimeType}'
        ]);
    }
  }
}
