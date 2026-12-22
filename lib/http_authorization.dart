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
import 'limits.dart';
import 'verify.dart';

/// Token validity window, in seconds (NIP-98 spec): the
/// event's `created_at` must be within this many seconds of
/// the server clock, in either direction.
const nip98WindowSeconds = 60;

/// Validates the NIP-98 `Authorization` header of a request,
/// everything except the Schnorr signature: header format,
/// event id, time window, and the `u`, `method` and `payload`
/// tags against the real request.
///
/// [method] is the real HTTP method (for example `POST`),
/// [urls] the URLs accepted for the `u` tag (the request URL
/// and its ws/http relay variants, with path and query; see
/// [urlsNip98]), [body] the exact body bytes received and
/// [now] the server clock in Unix seconds. Returns the
/// candidate event, or null when anything does not line up.
/// The caller verifies the signature (the NIP-86 RPC sends it
/// to the isolate pool and checks admin first, so a flood of
/// junk tokens does not cost Schnorr verification on the main
/// isolate) and also decides who is authorized (admin, etc.).
Event? nip98EventWithoutSignature({
  required String? header,
  required String method,
  required Set<String> urls,
  required List<int> body,
  required int now,
}) {
  if (header == null || !header.startsWith('Nostr ')) return null;
  Event? e;
  try {
    final text = utf8.decode(base64Decode(header.substring(6)));
    // Same depth cap as a WS message, checked before
    // decoding (see limits.dart, maxJsonDepth): the header
    // does not go through the message rate limit.
    if (jsonTooDeep(text)) return null;
    e = Event.fromJson(jsonDecode(text));
  } catch (_) {
    return null;
  }
  if (e == null || e.kind != 27235 || e.content.isNotEmpty) return null;
  // Same cap as NIP-42 AUTH before hashing (see limits.dart,
  // maxAuthSize): a legitimate token carries 3 short tags,
  // and a giant one used to charge the SHA-256 to the main
  // isolate.
  if (authTooLarge(e.content, e.tags)) return null;
  if (e.validateWithoutSignature() != null) return null; // shape + id
  if ((now - e.createdAt).abs() > nip98WindowSeconds) return null;

  // Exactly one tag of each, shaped [name, value]: with
  // duplicates the signer could show one value while the
  // server reads another.
  String? single(String name) {
    String? value;
    for (final t in e!.tags) {
      if (t.isEmpty || t[0] != name) continue;
      if (value != null || t.length != 2) return null;
      value = t[1];
    }
    return value;
  }

  bool duplicated(String name) =>
      e!.tags.where((t) => t.isNotEmpty && t[0] == name).length > 1;

  final u = single('u');
  if (u == null || duplicated('u') || !urls.contains(u)) return null;
  final methodTag = single('method');
  if (methodTag == null || duplicated('method') || methodTag != method) {
    return null;
  }
  final payload = single('payload');
  if (duplicated('payload')) return null;
  if (body.isNotEmpty && payload == null) return null;
  if (payload != null && payload != sha256.convert(body).toString()) {
    return null;
  }
  return e;
}

/// Like [nip98EventWithoutSignature], but also verifying the Schnorr
/// signature right here, on the calling isolate. Returns the
/// signer's pubkey, or null when the header does not validate.
/// The relay's hot path (NIP-86 RPC) uses the unsigned-check
/// version plus the isolate pool instead.
String? pubkeyNip98({
  required String? header,
  required String method,
  required Set<String> urls,
  required List<int> body,
  required int now,
}) {
  final e = nip98EventWithoutSignature(
    header: header,
    method: method,
    urls: urls,
    body: body,
    now: now,
  );
  if (e == null) return null;
  return verifySignature(e.pubkey, hexToBytes(e.id), e.sig) ? e.pubkey : null;
}

/// URLs accepted in the `u` tag for a request that arrived at
/// [host] with [pathQuery] (the path plus `?query` when one
/// was sent): the relay's ws/wss/http/https variants and
/// [publicUrl] when configured, all with the request's own
/// path and query. At the root the bare base without a
/// trailing `/` is also accepted, which is how NIP-86 clients
/// sign (`u` = the relay URL). Pass the result as the `urls`
/// argument of [nip98EventWithoutSignature] or [pubkeyNip98].
Set<String> urlsNip98(String host, String pathQuery, String? publicUrl) {
  final bases = <String>{
    if (publicUrl != null) publicUrl,
    'ws://$host',
    'wss://$host',
    'http://$host',
    'https://$host',
  };
  final urls = <String>{};
  for (final base in bases) {
    final noSlash = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    urls.add('$noSlash$pathQuery');
    if (pathQuery == '/') urls.add(noSlash);
  }
  return urls;
}
