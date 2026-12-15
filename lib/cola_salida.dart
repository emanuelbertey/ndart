/// Cola de salida por conexión con backpressure real: los
/// mensajes se encolan acá ya en bytes UTF-8 y una bomba
/// `async*` los entrega a la conexión (conexion_ws.dart), que
/// espera drenaje del socket cada 256 KiB sin flush y así deja
/// de tirar del generador cuando el cliente no lee. Así lo
/// encolado sin entregar se puede contar y acotar; escribiendo
/// directo al socket sin esperar drenaje se acumula sin límite
/// (ver limites.dart, maxColaSalidaBytes). Encolar bytes y no
/// texto: el tope es en bytes reales (un CJK es 1 code unit
/// UTF-16 y 3 bytes, un emoji 2 y 4; contando caracteres un
/// consumidor lento acumulaba hasta ~3x el tope antes del
/// corte, banco/bench_cola_utf8.py) y la difusión comparte los
/// mismos bytes entre suscriptores con el mismo subId en vez
/// de que cada bomba codifique el mismo texto
/// (difusion.dart, banco/bench_difusion_utf8.py).
///
/// Per-connection output queue with real backpressure:
/// messages are queued here already as UTF-8 bytes and an
/// `async*` pump hands them to the connection
/// (conexion_ws.dart), which waits for the socket to drain
/// every 256 KiB without flushing, so it stops pulling from
/// the generator when the client is not reading. That way
/// what is queued but undelivered can be counted and bounded;
/// writing straight to the socket without waiting for drain
/// would pile up without limit (see limites.dart,
/// maxColaSalidaBytes). Queueing bytes, not text: the cap is
/// in real bytes (a CJK character is 1 UTF-16 code unit and 3
/// bytes, an emoji 2 and 4; counting characters a slow
/// consumer piled up to about 3x the cap before being cut,
/// banco/bench_cola_utf8.py) and broadcast shares the same
/// bytes across subscribers with the same subId instead of
/// each pump encoding the same text (difusion.dart,
/// banco/bench_difusion_utf8.py).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'conexion_ws.dart';

/// Bounded per-connection output queue: see the library doc
/// above for why the pump and the byte cap exist.
class ColaSalida {
  /// Creates a queue capped at [topeBytes] queued bytes;
  /// [alSaturar] runs once when the cap is exceeded.
  ColaSalida(this.topeBytes, {required this.alSaturar});

  /// Tope de bytes encolados sin entregar al socket.
  ///
  /// Cap on bytes queued but not yet handed to the socket.
  final int topeBytes;

  /// Se llama una vez cuando la cola supera el tope: el cliente
  /// no lee al ritmo que se le difunde y hay que cortarlo.
  ///
  /// Called once when the queue exceeds the cap: the client is
  /// not reading as fast as it is being broadcast to and has to
  /// be cut off.
  final void Function() alSaturar;

  final _cola = ListQueue<Uint8List>();
  var _bytes = 0;
  var _cerrada = false;
  Completer<void>? _hayDatos;
  final _esperasDrenaje = <Completer<void>>[];
  Future<void>? _bomba;

  /// Whether the queue is closed (saturated or shut down).
  bool get cerrada => _cerrada;

  /// Bytes currently queued but not yet handed to the socket.
  int get bytesEncolados => _bytes;

  /// Arranca la bomba hacia [ws]. El futuro queda guardado para
  /// poder esperar que lo encolado salga antes de cerrar.
  ///
  /// Starts the pump toward [ws]. The future is kept so callers
  /// can wait for what is queued to go out before closing.
  void bombear(ConexionWs ws) {
    _bomba = ws.agregarFlujo(_flujo());
  }

  /// Completes when the pump started by [bombear] finishes
  /// (already complete if the pump never started).
  Future<void> get bombaTerminada => _bomba ?? Future<void>.value();

  Stream<Uint8List> _flujo() async* {
    while (!_cerrada) {
      if (_cola.isEmpty) {
        _hayDatos = Completer<void>();
        await _hayDatos!.future;
        continue;
      }
      final bytes = _cola.removeFirst();
      _bytes -= bytes.length;
      _avisarDrenaje();
      yield bytes;
    }
  }

  /// Encola [texto] codificándolo a UTF-8 una sola vez; si la
  /// cola supera el tope se descarta todo lo encolado (liberar
  /// memoria ya) y se avisa para cortar la conexión. Tras
  /// cerrar, encolar es no-op (y ni se codifica).
  ///
  /// Queues [texto], encoding it to UTF-8 once; if the queue
  /// exceeds the cap, everything queued is dropped (freeing
  /// memory right away) and the saturation callback fires so
  /// the connection is cut. After closing, queueing is a no-op
  /// (and nothing is even encoded).
  void encolar(String texto) {
    if (_cerrada) return;
    encolarBytes(utf8.encode(texto));
  }

  /// Encola [bytes] ya codificados, compartidos tal cual con
  /// otras colas cuando el mismo mensaje va a muchos
  /// suscriptores (difusión): no mutarlos. Mismo tope y corte
  /// que [encolar].
  ///
  /// Queues already-encoded [bytes], shared as-is with other
  /// queues when the same message goes to many subscribers
  /// (broadcast): do not mutate them. Same cap and cut as
  /// [encolar].
  void encolarBytes(Uint8List bytes) {
    if (_cerrada) return;
    _cola.add(bytes);
    _bytes += bytes.length;
    _despertar();
    if (_bytes > topeBytes) {
      cerrar();
      alSaturar();
    }
  }

  /// Espera a que lo encolado baje a un cuarto del tope (o a que
  /// la cola se cierre): el productor grande (REQ) manda por
  /// tandas sin que un cliente que sí lee parezca lento solo por
  /// el tamaño total de su pedido.
  ///
  /// Waits until what is queued drops to a quarter of the cap
  /// (or the queue closes): the large producer (REQ) sends in
  /// batches so a client that is reading does not look slow
  /// just because of the total size of its request.
  Future<void> esperarDrenaje() async {
    while (!_cerrada && _bytes > topeBytes ~/ 4) {
      final espera = Completer<void>();
      _esperasDrenaje.add(espera);
      await espera.future;
    }
  }

  /// Descarta lo encolado y termina el flujo. Lo ya entregado al
  /// socket (acotado por el flush de la bomba) queda hasta que
  /// el cliente drene o el ping lo corte.
  ///
  /// Drops what is queued and ends the stream. What was already
  /// handed to the socket (bounded by the pump flush) stays
  /// until the client drains it or the ping cuts it off.
  void cerrar() {
    if (_cerrada) return;
    _cerrada = true;
    _cola.clear();
    _bytes = 0;
    _despertar();
    _avisarDrenaje();
  }

  void _despertar() {
    final c = _hayDatos;
    _hayDatos = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  void _avisarDrenaje() {
    if (_cerrada || _bytes <= topeBytes ~/ 4) {
      for (final c in _esperasDrenaje) {
        if (!c.isCompleted) c.complete();
      }
      _esperasDrenaje.clear();
    }
  }
}
