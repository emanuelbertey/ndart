// NIP-98, kind 27235: HTTP authorization token.
//
// To authorize an HTTP request (here, the NIP-86 relay
// management RPC), the client signs an ephemeral kind 27235
// event with empty content and three tags: ["u", url] with
// the full request URL, ["method", "POST"] with the HTTP
// method, and ["payload", hex] with the SHA-256 of the body.
// The event JSON is base64-encoded into the header
// "Authorization: Nostr <base64>". The server accepts it only
// within 60 seconds and only for that exact URL, method and
// body, so the token cannot be replayed on another request.
// The event is never published over WebSocket.
//
// This example builds such a header and checks it with
// pubkeyNip98 (the same validation ndart runs), then shows a
// tampered body and a stale token being rejected.
//
// Run it from the package root:
//
//   dart run example/nip98/kind27235.dart

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/autorizacion_http.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';

String headerFor(ClavesNostr keys, String url, List<int> body,
    {int? createdAt}) {
  final token = Event.create(
    keys,
    kind: 27235,
    content: '',
    createdAt: createdAt,
    tags: [
      ['u', url],
      ['method', 'POST'],
      ['payload', sha256.convert(body).toString()],
    ],
  );
  return 'Nostr ${base64Encode(utf8.encode(jsonEncode(token.toJson())))}';
}

void main() {
  final admin = ClavesNostr.generar();
  const url = 'https://relay.example.com/';
  final body = utf8.encode('{"method":"supportedmethods","params":[]}');
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final urls = urlsNip98('relay.example.com', '/', url);

  final header = headerFor(admin, url, body);
  final pubkey = pubkeyNip98(
    header: header,
    metodo: 'POST',
    urls: urls,
    cuerpo: body,
    ahora: now,
  );
  print('authorized pubkey: $pubkey');
  print('matches signer: ${pubkey == admin.publica}');

  final tampered = pubkeyNip98(
    header: header,
    metodo: 'POST',
    urls: urls,
    cuerpo: utf8.encode('{"method":"banpubkey","params":[]}'),
    ahora: now,
  );
  print('different body rejected: ${tampered == null}');

  final stale = pubkeyNip98(
    header: headerFor(admin, url, body, createdAt: now - 3600),
    metodo: 'POST',
    urls: urls,
    cuerpo: body,
    ahora: now,
  );
  print('stale token rejected: ${stale == null}');
}
