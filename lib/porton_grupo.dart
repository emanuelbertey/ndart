/// Portón de lectura y difusión en vivo de grupos NIP-29.
///
/// Read gate and live broadcast for NIP-29 groups.
library;

import 'conexion_ws.dart';

import 'difusion.dart';
import 'evento.dart';
import 'reconstruccion_grupo.dart';
import 'sesion.dart';
import 'tags_grupo.dart';

/// Difusión en vivo: privado solo a miembros autenticados (el
/// destinatario de un 9000/9001 sí recibe su alta/baja), metadata
/// oculta solo a miembros.
///
/// El portón se resuelve una vez por evento y devuelve la prueba
/// por conjunto autenticado: antes `puedeLeerGrupo` corría por
/// cliente conectado, re-escaneando los tags del evento y
/// tocando el LRU de estado en cada llamada — O(clientes × tags)
/// en el hilo principal aunque el evento no fuera de grupo
/// (kind 1 con 2.000 tags y 100 clientes: ~2,9 ms/evento solo
/// en el portón, banco/bench_porton_grupo.dart). Ahora por
/// cliente queda solo probar membresía.
///
/// Live broadcast gate: a private group goes only to
/// authenticated members (the target of a 9000/9001 still
/// receives their own addition/removal), and hidden metadata
/// only to members.
///
/// The gate is resolved once per event and returns a test over
/// the authenticated set: `puedeLeerGrupo` used to run per
/// connected client, re-scanning the event tags and touching
/// the state LRU on every call — O(clients × tags) on the main
/// thread even for non-group events (kind 1 with 2,000 tags
/// and 100 clients: ~2.9 ms/event in the gate alone,
/// banco/bench_porton_grupo.dart). Now each client only needs
/// the membership test.
bool Function(Set<String> autenticados) portonGrupo(Sesion sesion, Evento e) {
  if (e.kind >= 39000 && e.kind <= 39005) {
    final d = tag1DeGrupo(e, 'd');
    if (d == null) return (_) => true;
    final estado = estadoGrupo(sesion, d);
    if (estado == null || !estado.oculto) return (_) => true;
    final miembros = estado.miembros;
    return (aut) => aut.any(miembros.contains);
  }
  final h = tag1DeGrupo(e, 'h');
  if (h == null) return (_) => true;
  final estado = estadoGrupo(sesion, h);
  if (estado == null || !estado.privado) return (_) => true;
  final miembros = estado.miembros;
  // El destinatario de un 9000/9001 sí recibe su alta/baja.
  // The target of a 9000/9001 does receive their own
  // addition/removal.
  final destinatario =
      (e.kind == 9000 || e.kind == 9001) ? tag1DeGrupo(e, 'p') : null;
  return (aut) =>
      aut.any(miembros.contains) ||
      (destinatario != null && aut.contains(destinatario));
}

/// Whether a connection authenticated as [autenticados] may
/// read event [e] under the NIP-29 group gate (see
/// [portonGrupo]). Convenience wrapper for a single check;
/// the broadcast path resolves the gate once per event
/// instead.
bool puedeLeerGrupo(Sesion sesion, Evento e, Set<String> autenticados) =>
    portonGrupo(sesion, e)(autenticados);

/// Broadcasts group event [e] live to every subscription that
/// matches it and passes the NIP-29 gate.
///
/// The event is encoded once and the gate is tested once per
/// candidate connection, so a private or hidden group never
/// leaks to unauthenticated or non-member clients.
void difundirGrupo(Sesion sesion, Evento e) {
  final porton = portonGrupo(sesion, e);
  // Evento codificado una vez, prefijo por subId (difusion.dart).
  // Event encoded once, prefix per subId (difusion.dart).
  final textos = TextosEvento(e);
  // Solo las candidatas por kind/autor (índices en sesion.dart); el
  // portón se prueba una vez por conexión candidata.
  // Only the kind/author candidates (indexes in sesion.dart);
  // the gate is tested once per candidate connection.
  final pasaPorton = <ConexionWs, bool>{};
  for (final sub in sesion.candidatas(e)) {
    final pasa = pasaPorton.putIfAbsent(
        sub.ws, () => porton(sesion.autenticados[sub.ws] ?? const <String>{}));
    if (!pasa) continue;
    if (sub.filtros.any((f) => f.coincide(e))) {
      sesion.enviarBytes(sub.ws, textos.para(sub.subId));
    }
  }
}
