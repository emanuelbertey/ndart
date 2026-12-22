// NIP-86, kind 27235: relay management RPC authorization.
//
// NIP-86 lets a relay admin manage the relay (ban pubkeys,
// allow kinds, rename it, ...) with JSON-RPC calls sent as
// HTTP POSTs to the same URI as the WebSocket. There is no
// management event kind of its own: each call is authorized
// by a NIP-98 kind 27235 token in the Authorization header,
// signed by an admin key, binding the exact URL, method and
// body hash. The body is plain JSON, for example:
//
//   {"method": "banpubkey", "params": ["<pubkey>", "spam"]}
//
// and the relay answers {"result": ..., "error": ...}.
// Asking for "supportedmethods" returns the list ndart
// exposes as methods86.
//
// This example builds one such call, signs its token, and
// checks it with pubkeyNip98, the same validation the relay
// runs before executing anything.
//
// Run it from the package root:
//
//   dart run example/nip86/kind27235.dart

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/http_authorization.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/management_rpc.dart';

void main() {
  // In production this is the relay identity or a configured
  // admin key; a fresh key pair stands in for it here.
  final admin = NostrKeys.generate();
  final banned = NostrKeys.generate();

  print('supported methods: ${methods86.length}');
  print('banpubkey supported: ${methods86.contains('banpubkey')}');

  const url = 'https://relay.example.com/';
  final body = utf8.encode(
    jsonEncode({
      'method': 'banpubkey',
      'params': [banned.publicKey, 'spam'],
    }),
  );

  // The kind 27235 token binds this URL, the POST method and
  // the SHA-256 of the exact body bytes.
  final token = Event.create(
    admin,
    kind: 27235,
    content: '',
    tags: [
      ['u', url],
      ['method', 'POST'],
      ['payload', sha256.convert(body).toString()],
    ],
  );
  final header =
      'Nostr ${base64Encode(utf8.encode(jsonEncode(token.toJson())))}';
  print('Authorization: ${header.substring(0, 32)}...');
  print('body: ${utf8.decode(body)}');

  // The relay side: recover the signer only if the token is
  // fresh and matches this request exactly.
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final pubkey = pubkeyNip98(
    header: header,
    method: 'POST',
    urls: urlsNip98('relay.example.com', '/', url),
    body: body,
    now: now,
  );
  print('authorized admin: ${pubkey == admin.publicKey}');
}
