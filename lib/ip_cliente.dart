/// IP real del cliente para los límites por IP.
///
/// Detrás de un proxy local (Caddy en la misma máquina, el
/// despliegue casero de xlbit) la conexión TCP llega siempre
/// desde 127.0.0.1: sin esto, el tope de conexiones por IP y
/// los ritmos por IP se comparten entre TODOS los visitantes
/// y el visitante 101 rebota 429 aunque sea su primera
/// conexión (medido en el relay público de Emanuel,
/// 2026-12-17: 429 con una sola conexión propia).
///
/// La cabecera X-Forwarded-For solo se cree cuando quien
/// conecta es loopback, o sea un proxy de la misma máquina:
/// un cliente de internet que conecta directo no puede
/// falsificar su IP con la cabecera. De la cadena se toma la
/// ÚLTIMA entrada, la que agregó el proxy local con la IP
/// que él vio; las anteriores las pudo inventar el cliente.
///
/// The client's real IP for the per-IP limits.
///
/// Behind a local proxy (Caddy on the same machine, xlbit's
/// home deployment) the TCP connection always arrives from
/// 127.0.0.1: without this, the per-IP connection cap and
/// the per-IP rates are shared by ALL visitors and visitor
/// 101 is rejected 429 on their first connection (measured
/// on Emanuel's public relay, 2026-12-17: 429 with a single
/// own connection).
///
/// The X-Forwarded-For header is only trusted when the
/// connecting peer is loopback, i.e. a proxy on the same
/// machine: a direct internet client cannot spoof its IP
/// with the header. The LAST chain entry is taken, the one
/// the local proxy appended with the IP it saw; earlier
/// entries may have been invented by the client.
library;

import 'dart:io';

/// True when [ip] is a loopback address (127.0.0.0/8 or ::1).
bool esLoopback(String? ip) {
  if (ip == null) return false;
  final direccion = InternetAddress.tryParse(ip);
  return direccion != null && direccion.isLoopback;
}

/// The IP the per-IP limits should key on: [ipConexion] (the
/// TCP peer) unless that peer is loopback and [xForwardedFor]
/// carries a valid last entry, which is then the real client
/// behind the local proxy. A missing or malformed header
/// falls back to [ipConexion].
String ipCliente(String? ipConexion, String? xForwardedFor) {
  if (!esLoopback(ipConexion) || xForwardedFor == null) {
    return ipConexion ?? '';
  }
  final ultima = xForwardedFor.split(',').last.trim();
  final direccion = InternetAddress.tryParse(ultima);
  if (direccion == null) return ipConexion ?? '';
  return direccion.address;
}
