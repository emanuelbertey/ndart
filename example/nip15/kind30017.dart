// NIP-15, kind 30017: marketplace stall.
//
// The stall is addressable: it replaces by author + kind
// + `d`, and the `d` tag MUST equal the `id` inside the
// JSON `content`, so editing the stall updates the same
// one and clients can tie orders to it. The content
// carries `name`, `currency` and the `shipping` zones
// (each with id, cost and regions) the buyer picks from.
// Products (kind 30018) point back to this stall with
// their `stall_id`. Checkout itself goes encrypted in
// kind 4 (NIP-04), so the relay never sees it; it only
// validates the shape, stores and broadcasts. Note the
// spec marks NIP-15 unrecommended and suggests NIP-99
// instead, but clients that use it still work here.
//
// Run it from the package root:
//
//   dart run example/nip15/kind30017.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/marketplace.dart';

void main() {
  final comerciante = ClavesNostr.generar();

  final puesto = Evento.crear(
    comerciante,
    kind: 30017,
    content: jsonEncode({
      'id': 'puesto-mate',
      'name': 'Mates del sur',
      'description': 'Mates y bombillas',
      'currency': 'UYU',
      'shipping': [
        {
          'id': 'uy',
          'name': 'Uruguay',
          'cost': 150,
          'regions': ['Montevideo', 'Canelones'],
        },
        {
          'id': 'retiro',
          'cost': 0,
          'regions': ['Montevideo'],
        },
      ],
    }),
    tags: [
      ['d', 'puesto-mate'],
    ],
  );
  print('kind: ${puesto.kind}');
  print('valid: ${invalidMarketplaceReason(puesto) == null}');

  // A `d` that is not the content `id`: rejected, because
  // an edit would then create a second stall.
  final otroD = Evento.crear(
    comerciante,
    kind: 30017,
    content: puesto.content,
    tags: [
      ['d', 'otro-puesto'],
    ],
  );
  print('d != id: ${invalidMarketplaceReason(otroD)}');

  // No shipping zones: the buyer could not pick one.
  final sinEnvio = Evento.crear(
    comerciante,
    kind: 30017,
    content: jsonEncode({
      'id': 'puesto-mate',
      'name': 'Mates del sur',
      'currency': 'UYU',
      'shipping': <Object?>[],
    }),
    tags: [
      ['d', 'puesto-mate'],
    ],
  );
  print('no shipping: ${invalidMarketplaceReason(sinEnvio)}');
}
