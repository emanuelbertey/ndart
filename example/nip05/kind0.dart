// NIP-05, kind 0: DNS identifier in profile metadata.
//
// The `nip05` field of a kind 0 profile is an email-like
// identifier, `<local-part>@<domain>`. A client resolves it
// by fetching `https://<domain>/.well-known/nostr.json`
// with `?name=<local-part>` and checking the returned
// pubkey matches the profile's author. That lookup is the
// client's job; the relay never downloads anything and only
// validates the shape, so a stored identifier is one a
// client can actually resolve.
//
// This example signs a profile with a valid identifier,
// checks it with the same validation the relay runs, shows
// the root form `_@domain`, and shows a broken identifier
// the relay would reject instead of storing.
//
// Run it from the package root:
//
//   dart run example/nip05/kind0.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/dns_identifier.dart';

void main() {
  final ana = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A normal identifier: lowercase local-part, real domain.
  final profile = Event.create(
    ana,
    kind: 0,
    content: jsonEncode({'name': 'ana', 'nip05': 'ana@example.com'}),
    createdAt: now,
  );
  print(
    'profile valid: '
    '${invalidDnsIdentifierReason(profile) == null}',
  );
  print('shape check: ${isValidNip05Identifier('ana@example.com')}');

  // The root identifier `_@domain` is shown as the bare
  // domain by clients, and an empty `nip05` removes it.
  print('root valid: ${isValidNip05Identifier('_@example.com')}');
  final removed = Event.create(
    ana,
    kind: 0,
    content: jsonEncode({'name': 'ana', 'nip05': ''}),
    createdAt: now + 10,
  );
  print(
    'removed valid: '
    '${invalidDnsIdentifierReason(removed) == null}',
  );

  // Uppercase in the local-part breaks the spec's charset,
  // so the relay rejects the profile instead of storing it.
  final broken = Event.create(
    ana,
    kind: 0,
    content: jsonEncode({'name': 'ana', 'nip05': 'Ana@example.com'}),
    createdAt: now + 20,
  );
  print('broken identifier: ${invalidDnsIdentifierReason(broken)}');
}
