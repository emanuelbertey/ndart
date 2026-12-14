/// NIP-98 Autorización HTTP: el cliente firma un evento efímero
/// kind 27235 con `content` vacío y tags `u` (URL completa del
/// pedido, query incluida), `method` (método HTTP en mayúsculas)
/// y `payload` (SHA-256 hex del cuerpo, obligatorio si el cuerpo
/// no está vacío); lo manda base64 en `Authorization: Nostr ...`.
/// El servidor verifica firma, que `created_at` esté a ±60 s,
/// y que `u`/`method`/`payload` sean exactamente los del pedido:
/// un token firmado para otra URL, otro método u otro cuerpo no
/// sirve acá (anti-replay entre pedidos distintos).
///
/// Acá se usa para autorizar el RPC NIP-86 (solo admins). El
/// evento 27235 no se publica por WebSocket: difundirlo regalaría
/// el token a cualquier suscripto dentro de su ventana de 60 s.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'evento.dart';
import 'hex.dart';
import 'limites.dart';
import 'verificar.dart';

/// Ventana de validez del token, en segundos (spec NIP-98).
const ventanaNip98Segundos = 60;

/// Valida el header `Authorization` NIP-98 de un pedido, todo
/// menos la firma Schnorr: formato, id, ventana de tiempo y
/// tags `u`/`method`/`payload` contra el pedido real.
///
/// [metodo] es el método HTTP real (p. ej. `POST`), [urls] las
/// URLs aceptadas para el tag `u` (la del pedido y sus variantes
/// ws/http del relay, con path y query), [cuerpo] los bytes
/// exactos recibidos y [ahora] el reloj del servidor en segundos
/// unix. Devuelve el evento candidato o null si algo no cierra;
/// la firma la verifica el llamador (el RPC NIP-86 la manda al
/// pool de isolates y chequea admin antes: una inundación de
/// tokens basura no debe costar Schnorr en el hilo principal,
/// banco/bench_rpc_firma.py). Quién está autorizado (admin,
/// etc.) también lo decide el llamador.
Evento? eventoNip98SinFirma({
  required String? header,
  required String metodo,
  required Set<String> urls,
  required List<int> cuerpo,
  required int ahora,
}) {
  if (header == null || !header.startsWith('Nostr ')) return null;
  Evento? e;
  try {
    e = Evento.desdeJson(
        jsonDecode(utf8.decode(base64Decode(header.substring(6)))));
  } catch (_) {
    return null;
  }
  if (e == null || e.kind != 27235 || e.content.isNotEmpty) return null;
  // Mismo tope que el AUTH NIP-42 antes de hashear (ver
  // limites.dart, maxTamanoAuth): el token legítimo trae 3 tags
  // cortos y uno gigante cobraba el SHA-256 en el hilo principal.
  if (authDemasiadoGrande(e.content, e.tags)) return null;
  if (e.validarSinFirma() != null) return null; // formato + id
  if ((ahora - e.createdAt).abs() > ventanaNip98Segundos) return null;

  // Un solo tag de cada uno, con exactamente [nombre, valor]:
  // con duplicados el firmante podría mostrar un valor y que el
  // servidor lea otro.
  String? unico(String nombre) {
    String? valor;
    for (final t in e!.tags) {
      if (t.isEmpty || t[0] != nombre) continue;
      if (valor != null || t.length != 2) return null;
      valor = t[1];
    }
    return valor;
  }

  bool duplicado(String nombre) =>
      e!.tags.where((t) => t.isNotEmpty && t[0] == nombre).length > 1;

  final u = unico('u');
  if (u == null || duplicado('u') || !urls.contains(u)) return null;
  final metodoTag = unico('method');
  if (metodoTag == null || duplicado('method') || metodoTag != metodo) {
    return null;
  }
  final payload = unico('payload');
  if (duplicado('payload')) return null;
  if (cuerpo.isNotEmpty && payload == null) return null;
  if (payload != null && payload != sha256.convert(cuerpo).toString()) {
    return null;
  }
  return e;
}

/// Como [eventoNip98SinFirma] pero verificando también la firma
/// Schnorr acá mismo, en el isolate que llama. Devuelve la
/// pubkey firmante o null. Para el camino caliente del relay
/// (RPC NIP-86) va la versión sin firma + pool de isolates.
String? pubkeyNip98({
  required String? header,
  required String metodo,
  required Set<String> urls,
  required List<int> cuerpo,
  required int ahora,
}) {
  final e = eventoNip98SinFirma(
      header: header, metodo: metodo, urls: urls, cuerpo: cuerpo, ahora: ahora);
  if (e == null) return null;
  return verificarFirma(e.pubkey, hexABytes(e.id), e.sig) ? e.pubkey : null;
}

/// URLs aceptadas en el tag `u` para un pedido que llegó a
/// [host] con [pathQuery] (path + `?query` si vino): las variantes
/// ws/wss/http/https del relay y la [urlPublica] si está
/// configurada, todas con el mismo path y query del pedido. En la
/// raíz también vale la base sin `/` final, que es como firman
/// los clientes NIP-86 (`u` = URL del relay).
Set<String> urlsNip98(String host, String pathQuery, String? urlPublica) {
  final bases = <String>{
    if (urlPublica != null) urlPublica,
    'ws://$host',
    'wss://$host',
    'http://$host',
    'https://$host',
  };
  final urls = <String>{};
  for (final base in bases) {
    final sinBarra =
        base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    urls.add('$sinBarra$pathQuery');
    if (pathQuery == '/') urls.add(sinBarra);
  }
  return urls;
}
