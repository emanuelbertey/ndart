/// Handler del mensaje CLOSE: baja la suscripción.
///
/// Handler for the CLOSE message (NIP-01): drops the
/// subscription named by the client, so the relay stops
/// sending it stored and live events.
library;

import '../conexion_ws.dart';

import '../sesion.dart';

/// Atiende un mensaje CLOSE de un cliente.
///
/// Handles one CLOSE message from a client.
///
/// [mensaje] is the decoded client message; its second element
/// must be the subscription id string given in the earlier REQ.
/// The subscription is removed from [sesion] for connection
/// [ws], along with its diffusion index entries. A malformed
/// message (missing or non-string id) and an unknown
/// subscription id are silently ignored: NIP-01 defines no
/// reply for CLOSE.
void alClose(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  if (mensaje.length >= 2 && mensaje[1] is String) {
    sesion.quitarSuscripcion(ws, mensaje[1] as String);
  }
}
