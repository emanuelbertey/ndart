// NIP-67, kind 1: completeness hints on EOSE.
//
// When a client asks for kind 1 notes with a small limit,
// the relay answers the matching EVENT messages and closes
// the stored part with an EOSE that carries hints:
//
//   ["REQ", "s1", {"kinds": [1], "limit": 2}]
//   ["EVENT", "s1", { ... newest note ... }]
//   ["EVENT", "s1", { ... second newest note ... }]
//   ["EOSE", "s1", ["more"]]
//
// The hints this relay sends are "more" (something matching
// was left unsent, because of the limit or the relay's own
// cap), "auth" (hidden events might become visible after
// authenticating) and "finish" (everything matching was
// sent). The relay knows "more" without counting every
// match: each filter query asks for limit + 1 rows and the
// extra row proves there is more.
//
// Run it from the package root:
//
//   dart run example/nip67/kind1.dart

import 'dart:convert';

import 'package:ndart/filter.dart';

void main() {
  // The filter a client would send inside its REQ.
  final filtro = Filter({
    'kinds': [1],
    'limit': 2,
  });
  print('kinds: ${filtro.kinds}, limit: ${filtro.limit}');

  // The REQ on the wire, and the EOSE hints for the three
  // cases: more left, auth could reveal more, all sent.
  print(
    jsonEncode([
      'REQ',
      's1',
      {'kinds': filtro.kinds, 'limit': filtro.limit},
    ]),
  );
  print(
    jsonEncode([
      'EOSE',
      's1',
      ['more'],
    ]),
  );
  print(
    jsonEncode([
      'EOSE',
      's1',
      ['auth'],
    ]),
  );
  print(
    jsonEncode([
      'EOSE',
      's1',
      ['finish'],
    ]),
  );
}
