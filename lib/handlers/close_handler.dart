/// Handler del mensaje CLOSE: baja la suscripción.
library;

import 'dart:io';

import '../sesion.dart';

void alClose(Sesion sesion, WebSocket ws, List<dynamic> mensaje) {
  if (mensaje.length >= 2 && mensaje[1] is String) {
    sesion.quitarSuscripcion(ws, mensaje[1] as String);
  }
}
