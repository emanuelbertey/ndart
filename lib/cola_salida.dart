/// Cola de salida por conexión con backpressure real: los textos
/// se encolan acá y una bomba `async*` los entrega a la
/// conexión (conexion_ws.dart), que espera drenaje del socket
/// cada 256 KiB sin flush y así deja de tirar del generador
/// cuando el cliente no lee. Así lo encolado sin entregar se
/// puede contar y acotar; escribiendo directo al socket sin
/// esperar drenaje se acumula sin límite (ver limites.dart,
/// maxColaSalidaBytes).
///
/// Per-connection output queue with real backpressure: texts are
/// queued here and an `async*` pump hands them to the connection
/// (conexion_ws.dart), which waits for the socket to drain every
/// 256 KiB without flushing, so it stops pulling from the
/// generator when the client is not reading. That way what is
/// queued but undelivered can be counted and bounded; writing
/// straight to the socket without waiting for drain would pile
/// up without limit (see limites.dart, maxColaSalidaBytes).
library;

import 'dart:async';
import 'dart:collection';
import 'conexion_ws.dart';

/// Bytes que [texto] ocupa en UTF-8, sin codificarlo (sin
/// asignar la lista de bytes): el tope de la cola es en bytes,
/// pero `String.length` cuenta code units UTF-16 — un carácter
/// CJK es 1 code unit y 3 bytes, un emoji 2 y 4, así que
/// contando caracteres un consumidor lento acumulaba hasta ~3x
/// el tope en bytes reales antes del corte (medido con
/// banco/bench_cola_utf8.py: tope 4 MiB, 10,3 MB encolados y
/// seguía conectado). Cuesta ~1,6 ns/carácter, así que se
/// cuenta una vez por texto y la difusión reusa el número para
/// cada suscripto (ver Sesion.enviarTexto). Un surrogate suelto
/// cuenta 3: utf8.encode lo reemplaza por U+FFFD.
///
/// Bytes [texto] takes in UTF-8, without encoding it (without
/// allocating the byte list): the queue cap is in bytes, but
/// `String.length` counts UTF-16 code units — a CJK character
/// is 1 code unit and 3 bytes, an emoji 2 and 4, so counting
/// characters a slow consumer piled up to about 3x the cap in
/// real bytes before being cut. It costs about 1.6 ns per
/// character, so it is counted once per text and broadcast
/// reuses the number for every subscriber (see
/// Sesion.enviarTexto). A lone surrogate counts 3: utf8.encode
/// replaces it with U+FFFD.
int largoUtf8(String texto) {
  var bytes = 0;
  final n = texto.length;
  for (var i = 0; i < n; i++) {
    final c = texto.codeUnitAt(i);
    if (c < 0x80) {
      bytes++;
    } else if (c < 0x800) {
      bytes += 2;
    } else if (c >= 0xD800 && c < 0xDC00 && i + 1 < n) {
      final d = texto.codeUnitAt(i + 1);
      if (d >= 0xDC00 && d < 0xE000) {
        bytes += 4;
        i++;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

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

  /// Texto y sus bytes UTF-8 ya contados: al entregar no se
  /// vuelve a contar.
  final _cola = ListQueue<(String, int)>();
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

  Stream<String> _flujo() async* {
    while (!_cerrada) {
      if (_cola.isEmpty) {
        _hayDatos = Completer<void>();
        await _hayDatos!.future;
        continue;
      }
      final (texto, bytes) = _cola.removeFirst();
      _bytes -= bytes;
      _avisarDrenaje();
      yield texto;
    }
  }

  /// Encola [texto]; si la cola supera el tope se descarta todo
  /// lo encolado (liberar memoria ya) y se avisa para cortar la
  /// conexión. Tras cerrar, encolar es no-op. [bytesUtf8] viene
  /// contado de afuera cuando el mismo texto va a muchas colas
  /// (difusión); si no, se cuenta acá.
  ///
  /// Queues [texto]; if the queue exceeds the cap, everything
  /// queued is dropped (freeing memory right away) and the
  /// saturation callback fires so the connection is cut. After
  /// closing, queueing is a no-op. [bytesUtf8] comes counted
  /// from outside when the same text goes to many queues
  /// (broadcast); otherwise it is counted here.
  void encolar(String texto, [int? bytesUtf8]) {
    if (_cerrada) return;
    final bytes = bytesUtf8 ?? largoUtf8(texto);
    _cola.add((texto, bytes));
    _bytes += bytes;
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
