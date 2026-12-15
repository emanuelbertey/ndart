/// Portón de lectura y difusión en vivo de grupos NIP-29.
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
  final destinatario =
      (e.kind == 9000 || e.kind == 9001) ? tag1DeGrupo(e, 'p') : null;
  return (aut) =>
      aut.any(miembros.contains) ||
      (destinatario != null && aut.contains(destinatario));
}

bool puedeLeerGrupo(Sesion sesion, Evento e, Set<String> autenticados) =>
    portonGrupo(sesion, e)(autenticados);

void difundirGrupo(Sesion sesion, Evento e) {
  final porton = portonGrupo(sesion, e);
  // Evento codificado una vez, prefijo por subId (difusion.dart).
  final textos = TextosEvento(e);
  // Solo las candidatas por kind/autor (índices en sesion.dart); el
  // portón se prueba una vez por conexión candidata.
  final pasaPorton = <ConexionWs, bool>{};
  for (final sub in sesion.candidatas(e)) {
    final pasa = pasaPorton.putIfAbsent(
        sub.ws, () => porton(sesion.autenticados[sub.ws] ?? const <String>{}));
    if (!pasa) continue;
    if (sub.filtros.any((f) => f.coincide(e))) {
      final (texto, bytes) = textos.para(sub.subId);
      sesion.enviarTexto(sub.ws, texto, bytesUtf8: bytes);
    }
  }
}
