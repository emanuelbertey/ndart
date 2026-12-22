// NIP-55, kind 1: signing a note through an Android signer
// without the client ever seeing the private key.
//
// NIP-55 defines no event kind of its own; it defines how
// an Android client asks a separate signer app on the same
// device to approve each request. The same request travels
// by Intent (`nostrsigner:<payload>` plus extras), by
// Content Resolver (remembered permissions only, in the
// background), or by a `nostrsigner:` web URL. Here
// LocalAndroidSigner plays the signer role locally:
// BIP-340 signing and NIP-44 v2 encryption, with nip04
// unsupported (optional, deprecated, no AES in Dart here).
//
// This example asks the signer for its pubkey while
// pre-authorizing kind 1 signing, builds the sign_event
// intent for a kind 1 note, has the signer sign it, then
// shows the remembered-permission Content Resolver answer
// and a user rejection. The relay only ever receives the
// signed event.
//
// Run it from the package root:
//
//   dart run example/nip55/kind1.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/nip55.dart';

void main() {
  // The signer holds the keys; the client only ever holds
  // requests, results, and the signer's package name.
  final signer = LocalAndroidSigner(
    NostrKeys.generate(),
    package: 'com.example.signer',
  );

  // get_public_key may carry permissions to pre-authorize;
  // a kind limits sign_event to that kind only. Its intent
  // is the one case that omits the target package, because
  // the signer is not known yet.
  final askKey = Nip55Request(
    method: Nip55Method.getPublicKey,
    id: 'ask-key',
    permissions: [Nip55Permission(Nip55Method.signEvent, kind: 1)],
  );
  print('get_public_key intent: ${nip55Intent(askKey).uri}');
  final keyResult = signer.serve(askKey);
  print('public key: ${keyResult.result}');
  print('signer package: ${keyResult.package}');

  // sign_event carries the unsigned event as JSON text.
  // The client builds the intent for the known package and
  // the signer answers with the signature plus the signed
  // event, echoing the request id.
  final signNote = Nip55Request(
    method: Nip55Method.signEvent,
    id: 'sign-note',
    currentUser: keyResult.result,
    payload: jsonEncode({
      'created_at': 1700000000,
      'kind': 1,
      'tags': [
        ['t', 'nostr'],
      ],
      'content': 'signed through an Android signer',
    }),
  );
  final intent = nip55Intent(signNote, package: keyResult.package);
  print('sign_event intent type: ${intent.extras['type']}');
  final signed = signer.serve(signNote);
  final event = jsonDecode(signed.event!) as Map<String, dynamic>;
  print('kind 1 event id: ${event['id']}');
  print('author matches signer: ${event['pubkey'] == keyResult.result}');

  // With the permission remembered, the Content Resolver
  // answers in the background; without a record it returns
  // null and the client falls back to the Intent.
  print(
    'content resolver before remembering: '
    '${signer.serveContentResolver(signNote)}',
  );
  signer.rememberedPermissions.add(
    Nip55Permission(Nip55Method.signEvent, kind: 1),
  );
  final columns = signer.serveContentResolver(signNote);
  // BIP-340 signatures use fresh auxiliary randomness, so
  // compare the event id, which is the same either way.
  final columnsEvent = jsonDecode(columns!['event']!) as Map<String, dynamic>;
  print(
    'content resolver event id matches: '
    '${columnsEvent['id'] == event['id']}',
  );

  // A user rejection is `rejected` with RESULT_OK, not a
  // signer failure; a different resultCode would be one.
  final rejected = signer.serve(signNote, approved: false);
  final readBack = Nip55Result.fromIntent(
    Nip55Result.resultOk,
    rejected.toExtras(),
  );
  print('user rejection read back: ${readBack.rejected}');
}
