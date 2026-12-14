/// Cola de salida por conexión con backpressure real: los textos
/// se encolan acá y una bomba `async*` los entrega al WebSocket
/// con `addStream`, que deja de tirar del generador cuando el
/// buffer del socket se llena (medido: un cliente que no lee
/// frenó la bomba a los ~26 mensajes de 100 KB). Así lo encolado
/// sin entregar se puede contar y acotar; con `ws.add` directo
/// dart:io acumulaba sin límite (ver limites.dart,
/// maxColaSalidaBytes).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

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

class ColaSalida {
  ColaSalida(this.topeBytes, {required this.alSaturar});

  /// Tope de bytes encolados sin entregar al socket.
  final int topeBytes;

  /// Se llama una vez cuando la cola supera el tope: el cliente
  /// no lee al ritmo que se le difunde y hay que cortarlo.
  final void Function() alSaturar;

  /// Texto y sus bytes UTF-8 ya contados: al entregar no se
  /// vuelve a contar.
  final _cola = ListQueue<(String, int)>();
  var _bytes = 0;
  var _cerrada = false;
  Completer<void>? _hayDatos;
  final _esperasDrenaje = <Completer<void>>[];
  Future<void>? _bomba;

  bool get cerrada => _cerrada;
  int get bytesEncolados => _bytes;

  /// Arranca la bomba hacia [ws]. El futuro queda guardado para
  /// poder esperar el fin del stream antes de `ws.close()`
  /// (con el stream atado, close tira Bad state).
  void bombear(WebSocket ws) {
    _bomba = ws.addStream(_flujo()).catchError((Object _) {});
  }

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
  Future<void> esperarDrenaje() async {
    while (!_cerrada && _bytes > topeBytes ~/ 4) {
      final espera = Completer<void>();
      _esperasDrenaje.add(espera);
      await espera.future;
    }
  }

  /// Descarta lo encolado y termina el flujo. Lo ya entregado al
  /// socket (buffer interno de dart:io, acotado por la bomba)
  /// queda hasta que el cliente drene o el ping lo corte.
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
