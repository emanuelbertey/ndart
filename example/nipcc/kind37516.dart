// NIP-CC, kind 37516: a geocache treasure listing.
//
// The listing is addressable: the `d` tag names the cache
// and republishing replaces it. Geohash `g` tags form a
// prefix chain (each one a prefix of the longest) so
// clients can search by proximity filtering on `#g`.
// Difficulty `D` and terrain `T` run from 1 to 5, `S` is
// the container size, and the optional `verification`
// public key belongs to a key hidden at the spot: whoever
// finds the cache can prove it with a kind 7517 signed by
// that key. This example builds a listing and checks its
// shape with the same validation the relay runs on the
// way in.
//
// Run it from the package root:
//
//   dart run example/nipcc/kind37516.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/geocaching.dart';

void main() {
  final owner = ClavesNostr.generar();
  // The key hidden at the spot; only its public half is
  // published in the listing.
  final hiddenKey = ClavesNostr.generar();

  final treasure = Evento.crear(
    owner,
    kind: 37516,
    content: 'A small box under the old bridge.',
    tags: [
      ['d', 'old-bridge'],
      ['name', 'Under the old bridge'],
      ['g', 'u33'],
      ['g', 'u33d'],
      ['g', 'u33dc'],
      ['D', '2'],
      ['T', '3'],
      ['S', 'small'],
      ['t', 'traditional'],
      ['hint', 'Look behind the third pillar'],
      ['verification', hiddenKey.publica],
    ],
  );

  print('kind: ${treasure.kind}');
  print('name: ${treasure.tags[1][1]}');
  // Null means well formed: prefix chain, ratings and size
  // all in shape.
  print('rejection reason: ${motivoGeocachingInvalido(treasure)}');

  // The winner tag `F` only makes sense on a
  // `first-to-find` cache; without that modifier the
  // listing is rejected.
  final winner = ClavesNostr.generar();
  final premature = Evento.crear(
    owner,
    kind: 37516,
    content: '',
    tags: [
      ['d', 'old-bridge'],
      ['name', 'Under the old bridge'],
      ['g', 'u33dc'],
      ['D', '2'],
      ['T', '3'],
      ['S', 'small'],
      ['F', winner.publica],
    ],
  );
  print('winner without modifier: ${motivoGeocachingInvalido(premature)}');
}
