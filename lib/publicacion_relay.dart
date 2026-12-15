/// Publicación propia NIP-65/66 del relay hacia afuera,
/// gobernada por [publication] en relay.toml (orden de
/// Emanuel 2026-12-14): con auto_push = false (default) está
/// APAGADA — cero conexiones salientes, cero eventos propios
/// firmados hacia afuera. Con auto_push = true, el relay
/// firma con su identidad su lista 10002 (su URL), su
/// auto-monitoreo 30166 y su anuncio de monitor 10166, y los
/// publica por WebSocket como cliente a los relays semilla
/// configurados, al arrancar y cada interval_seconds.
/// Sin URL propia ([server] url) o sin semillas no publica
/// y avisa. La privada nunca sale ni se imprime.
///
/// The relay's own NIP-65/66 self-publication, governed by
/// `[publication]` in relay.toml: with `auto_push = false`
/// (the default) it is OFF — no outbound connections, no
/// self-signed events sent anywhere. With
/// `auto_push = true`, the relay signs, with its own
/// identity, its kind 10002 relay list (its URL), its
/// kind 30166 self-monitoring record and its kind 10166
/// monitor announcement, and publishes them over WebSocket
/// as a client to the configured seed relays, at startup
/// and then every `interval_seconds`. Without its own URL
/// (`[server] url`) or without seeds it does not publish
/// and warns instead. The private key never leaves the
/// process and is never printed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'config_relay.dart';
import 'evento.dart';
import 'identidad.dart';
import 'lista_relays.dart';
import 'limites.dart';
import 'nips_soportados.dart';

/// Publishes the relay's own NIP-65/66 events to seed
/// relays when `auto_push` is on; fully inert when off.
class PublicacionRelay {
  /// Creates the publisher for [config] signing with
  /// [identidad] (null means no identity, so nothing can
  /// be published). [alAvisar] receives warnings; by
  /// default they go to stderr prefixed with `aviso: `.
  PublicacionRelay(this.config, this.identidad,
      {void Function(String)? alAvisar})
      : _alAvisar = alAvisar ?? ((m) => stderr.writeln('aviso: $m'));

  /// Relay configuration; its `[publication]` settings
  /// govern whether and where anything is published.
  final ConfigRelay config;

  /// The relay identity that signs the self-events, or
  /// null when the relay has none.
  final IdentidadRelay? identidad;
  final void Function(String) _alAvisar;
  Timer? _reloj;
  bool _publicando = false;

  /// true si auto_push está encendido y hay con qué publicar.
  ///
  /// True when `auto_push` is on and there is something to
  /// publish with (identity, own URL and seeds), i.e. the
  /// periodic timer is running.
  bool get activa => _reloj != null;

  /// URL propia normalizada, o null si no está configurada o
  /// no es una URL de relay ws(s) válida.
  String? get _urlPropia {
    final url = config.urlPublica;
    return url == null ? null : urlRelayNormalizada(url);
  }

  /// Arranca la publicación si auto_push = true; si está
  /// apagada no hace nada (ni conexiones ni firmas).
  ///
  /// Starts publication when `auto_push = true`: publishes
  /// once right away and then on every interval. When off
  /// it does nothing at all — no connections, no signing.
  /// When on but missing the identity, the own URL or the
  /// seeds, it warns once and stays off.
  void iniciar() {
    if (!config.autoPush) return;
    if (identidad == null) {
      _alAvisar('[publication] auto_push=true without relay identity; '
          'not publishing 65/66');
      return;
    }
    if (_urlPropia == null) {
      _alAvisar('[publication] auto_push=true without [server] url; '
          'not publishing 65/66');
      return;
    }
    if (config.relaysPublicacion.isEmpty) {
      _alAvisar('[publication] auto_push=true without seed relays; '
          'not publishing 65/66');
      return;
    }
    _reloj = Timer.periodic(
        Duration(seconds: config.intervaloPublicacionSegundos),
        (_) => unawaited(publicarAhora()));
    unawaited(publicarAhora());
  }

  /// Stops the periodic publication timer, if running.
  /// A publish already in flight finishes on its own.
  void detener() {
    _reloj?.cancel();
    _reloj = null;
  }

  /// Eventos propios 10002/30166/10166 firmados con la
  /// identidad del relay. Solo se construyen con auto_push
  /// encendido y URL propia; si no, lista vacía.
  ///
  /// The relay's own kind 10002/30166/10166 events, signed
  /// with the relay identity. They are only built when
  /// `auto_push` is on and an own URL is configured;
  /// otherwise the list is empty and nothing is signed.
  List<Evento> eventosPropios() {
    final id = identidad;
    final url = _urlPropia;
    if (!config.autoPush || id == null || url == null) return const [];
    final info11 = jsonEncode({
      'name': config.nombre,
      'description': config.descripcion,
      'software': config.software,
      'version': config.version,
      'supported_nips': nipsSoportados,
      'supported_nip_extensions': extensionesNipSoportadas,
    });
    return [
      Evento.crear(id.claves, kind: 10002, content: '', tags: [
        ['r', url],
      ]),
      Evento.crear(id.claves, kind: 30166, content: info11, tags: [
        ['d', url],
        ['n', 'clearnet'],
        for (final nip in nipsSoportados) ['N', '$nip'],
        ['R', '!payment'],
        ['R', '!auth'],
        ['R', config.powMinimo > 0 ? 'pow' : '!pow'],
      ]),
      Evento.crear(id.claves, kind: 10166, content: '', tags: [
        ['frequency', '${config.intervaloPublicacionSegundos}'],
        ['timeout', 'open', '5000'],
        ['c', 'open'],
        ['c', 'read'],
        ['c', 'write'],
        ['c', 'nip11'],
      ]),
    ];
  }

  /// Publica los eventos propios en cada semilla. Devuelve
  /// cuántos OK aceptados hubo en total. Con auto_push
  /// apagado devuelve 0 sin abrir ninguna conexión.
  ///
  /// Publishes the self-events to every seed relay, all
  /// seeds in parallel, and returns how many `OK` replies
  /// accepted them in total. With `auto_push` off — or
  /// while a previous publish is still running — it
  /// returns 0 without opening any connection.
  Future<int> publicarAhora() async {
    if (!config.autoPush || _publicando) return 0;
    final eventos = eventosPropios();
    if (eventos.isEmpty || config.relaysPublicacion.isEmpty) return 0;
    _publicando = true;
    try {
      // Todas las semillas a la vez: en serie, una semilla lenta
      // demoraba a las demás su timeout entero (medido con
      // banco/bench_publicacion.py: 4 semillas con OK a los 2 s,
      // la última recibía sus EVENT 6,11 s después que la
      // primera; en paralelo el desfase es el de conectar).
      // La lista es del operador (relay.toml), no crece con
      // clientes, así que no hace falta acotar el paralelismo.
      // All seeds at once: in series, one slow seed delayed
      // the rest by its whole timeout. The list comes from
      // the operator (relay.toml) and does not grow with
      // clients, so the parallelism needs no bound.
      final resultados = await Future.wait([
        for (final semilla in config.relaysPublicacion)
          _publicarEn(semilla, eventos),
      ]);
      return resultados.fold<int>(0, (suma, n) => suma + n);
    } finally {
      _publicando = false;
    }
  }

  Future<int> _publicarEn(String semilla, List<Evento> eventos) async {
    WebSocket? ws;
    var aceptados = 0;
    try {
      ws =
          await WebSocket.connect(semilla).timeout(const Duration(seconds: 10));
      final pendientes = {for (final e in eventos) e.id};
      final completo = Completer<void>();
      final sub = ws.listen((mensaje) {
        // Solo se espera el OK, que es chico: un frame gigante
        // de la semilla no se decodifica (jsonDecode de un
        // string de decenas de MB en el hilo principal) ni un
        // frame binario revienta el cast.
        // Only the small OK reply is expected: a giant frame
        // from the seed is never decoded, and a binary frame
        // cannot break the cast.
        if (mensaje is! String || mensaje.length > 65536) return;
        try {
          final m = jsonDecodeAcotado(mensaje);
          if (m is List && m.length >= 3 && m[0] == 'OK') {
            if (pendientes.remove(m[1]) && m[2] == true) aceptados++;
            if (pendientes.isEmpty && !completo.isCompleted) {
              completo.complete();
            }
          }
        } catch (_) {
          // Respuesta que no es JSON nuestro: se ignora.
          // A reply that is not our JSON is simply ignored.
        }
      }, onError: (_) {
        if (!completo.isCompleted) completo.complete();
      }, onDone: () {
        if (!completo.isCompleted) completo.complete();
      });
      for (final e in eventos) {
        ws.add(jsonEncode(['EVENT', e.aJson()]));
      }
      await completo.future
          .timeout(const Duration(seconds: 10), onTimeout: () {});
      await sub.cancel();
    } catch (e) {
      _alAvisar('[publication] could not publish 65/66 to '
          '$semilla: $e');
    } finally {
      await ws?.close();
    }
    return aceptados;
  }
}
