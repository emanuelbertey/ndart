/// Handler del mensaje CLOSE: baja la suscripción.
library;

import '../conexion_ws.dart';

import '../sesion.dart';

void alClose(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  if (mensaje.length >= 2 && mensaje[1] is String) {
    sesion.quitarSuscripcion(ws, mensaje[1] as String);
  }
}
