/// Cliente WS mínimo para tests: cola de mensajes con espera.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class ClienteWs {
  ClienteWs(this.ws) {
    ws.listen((datos) {
      final mensaje = jsonDecode(datos as String) as List;
      if (_esperas.isNotEmpty) {
        _esperas.removeAt(0).complete(mensaje);
      } else {
        _cola.add(mensaje);
      }
    });
  }

  final WebSocket ws;
  final _cola = <List<dynamic>>[];
  final _esperas = <Completer<List<dynamic>>>[];

  void enviar(List<dynamic> mensaje) => ws.add(jsonEncode(mensaje));

  Future<List<dynamic>> siguiente() {
    if (_cola.isNotEmpty) return Future.value(_cola.removeAt(0));
    final c = Completer<List<dynamic>>();
    _esperas.add(c);
    // 15 s: en suite completa, con CPU compartida, la firma
    // Schnorr en Dart puro puede tardar más de 5 s en responder.
    return c.future.timeout(const Duration(seconds: 15));
  }

  /// Como [siguiente] pero devuelve null si no llega nada en
  /// [plazo], retirando la espera de la cola: un `.timeout()`
  /// sobre siguiente() deja el Completer encolado y el próximo
  /// mensaje lo completa a él, perdiéndose para el test.
  Future<List<dynamic>?> siguienteConTimeout(Duration plazo) async {
    if (_cola.isNotEmpty) return _cola.removeAt(0);
    final c = Completer<List<dynamic>>();
    _esperas.add(c);
    try {
      return await c.future.timeout(plazo);
    } on TimeoutException {
      _esperas.remove(c);
      return null;
    }
  }
}
