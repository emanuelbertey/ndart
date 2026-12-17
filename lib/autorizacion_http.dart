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
///
/// NIP-98 HTTP authorization: the client signs an ephemeral
/// kind 27235 event with empty `content` and `u` (the full
/// request URL, query included), `method` (the uppercase HTTP
/// method) and `payload` (the hex SHA-256 of the body,
/// required when the body is non-empty) tags, and sends it
/// base64-encoded in `Authorization: Nostr ...`. The server
/// checks the signature, that `created_at` is within 60
/// seconds, and that `u`, `method` and `payload` match the
/// request exactly, so a token signed for another URL, method
/// or body does not work here (anti-replay across requests).
///
/// Here it authorizes the NIP-86 RPC (admins only). The 27235
/// event is never published over WebSocket: broadcasting it
/// would hand the token to any subscriber inside its
/// 60-second window.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'event.dart';
import 'hex.dart';
import 'limites.dart';
import 'verificar.dart';

/// Ventana de validez del token, en segundos (spec NIP-98).
///
/// Token validity window, in seconds (NIP-98 spec): the
/// event's `created_at` must be within this many seconds of
/// the server clock, in either direction.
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
///
/// Validates the NIP-98 `Authorization` header of a request,
/// everything except the Schnorr signature: header format,
/// event id, time window, and the `u`, `method` and `payload`
/// tags against the real request.
///
/// [metodo] is the real HTTP method (for example `POST`),
/// [urls] the URLs accepted for the `u` tag (the request URL
/// and its ws/http relay variants, with path and query; see
/// [urlsNip98]), [cuerpo] the exact body bytes received and
/// [ahora] the server clock in Unix seconds. Returns the
/// candidate event, or null when anything does not line up.
/// The caller verifies the signature (the NIP-86 RPC sends it
/// to the isolate pool and checks admin first, so a flood of
/// junk tokens does not cost Schnorr verification on the main
/// isolate) and also decides who is authorized (admin, etc.).
Event? eventoNip98SinFirma({
  required String? header,
  required String metodo,
  required Set<String> urls,
  required List<int> cuerpo,
  required int ahora,
}) {
  if (header == null || !header.startsWith('Nostr ')) return null;
  Event? e;
  try {
    final texto = utf8.decode(base64Decode(header.substring(6)));
    // Mismo tope de profundidad que el mensaje WS antes de
    // decodificar (ver limites.dart, maxProfundidadJson): el
    // header no pasa por el rate limit de mensajes.
    if (jsonDemasiadoProfundo(texto)) return null;
    e = Event.fromJson(jsonDecode(texto));
  } catch (_) {
    return null;
  }
  if (e == null || e.kind != 27235 || e.content.isNotEmpty) return null;
  // Mismo tope que el AUTH NIP-42 antes de hashear (ver
  // limites.dart, maxTamanoAuth): el token legítimo trae 3 tags
  // cortos y uno gigante cobraba el SHA-256 en el hilo principal.
  // Same cap as NIP-42 AUTH before hashing (see limites.dart,
  // maxTamanoAuth): a legitimate token carries 3 short tags,
  // and a giant one used to charge the SHA-256 to the main
  // isolate.
  if (authDemasiadoGrande(e.content, e.tags)) return null;
  if (e.validateWithoutSignature() != null) return null; // formato + id
  if ((ahora - e.createdAt).abs() > ventanaNip98Segundos) return null;

  // Un solo tag de cada uno, con exactamente [nombre, valor]:
  // con duplicados el firmante podría mostrar un valor y que el
  // servidor lea otro.
  // Exactly one tag of each, shaped [name, value]: with
  // duplicates the signer could show one value while the
  // server reads another.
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
///
/// Like [eventoNip98SinFirma], but also verifying the Schnorr
/// signature right here, on the calling isolate. Returns the
/// signer's pubkey, or null when the header does not validate.
/// The relay's hot path (NIP-86 RPC) uses the unsigned-check
/// version plus the isolate pool instead.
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
///
/// URLs accepted in the `u` tag for a request that arrived at
/// [host] with [pathQuery] (the path plus `?query` when one
/// was sent): the relay's ws/wss/http/https variants and
/// [urlPublica] when configured, all with the request's own
/// path and query. At the root the bare base without a
/// trailing `/` is also accepted, which is how NIP-86 clients
/// sign (`u` = the relay URL). Pass the result as the `urls`
/// argument of [eventoNip98SinFirma] or [pubkeyNip98].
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
