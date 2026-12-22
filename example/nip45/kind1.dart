// NIP-45, kind 1: counting events without downloading them.
//
// A client that only wants to know how many kind 1 notes an
// author has published sends a COUNT instead of a REQ:
//
//   ["COUNT", "c1", {"kinds": [1], "authors": ["<pubkey>"]}]
//
// and the relay answers with the exact total:
//
//   ["COUNT", "c1", {"count": 42}]
//
// The count is exact, never approximated, and a filter's
// "limit" does not cap it: the limit bounds how many events
// a REQ returns, and a COUNT returns none. Private events
// (gift wraps, drafts, private groups) are only counted for
// connections authenticated as their owner.
//
// Run it from the package root:
//
//   dart run example/nip45/kind1.dart

import 'dart:convert';

import 'package:ndart/filter.dart';

void main() {
  // The filter a client would send inside its COUNT.
  final filtro = Filter({
    'kinds': [1],
    'authors': [
      '3bf0c63fcb93463407af933c6710a6a9b2a9c3f1c1c1c1c1c1c1c1c1c1c1c1c1c',
    ],
  });
  print('kinds: ${filtro.kinds}, authors: ${filtro.authors}');

  // The COUNT on the wire, and the relay's exact answer.
  print(
    jsonEncode([
      'COUNT',
      'c1',
      {'kinds': filtro.kinds, 'authors': filtro.authors},
    ]),
  );
  print(
    jsonEncode([
      'COUNT',
      'c1',
      {'count': 42},
    ]),
  );
}
