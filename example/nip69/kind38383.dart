// NIP-69, kind 38383: a peer-to-peer order.
//
// The order is an addressable event with empty content: the
// whole offer lives in its tags. `d` is the order id, `k`
// is sell or buy, `f` the ISO 4217 fiat currency, `s` the
// status, `amt` the satoshis (0 means quoted when someone
// accepts), `fa` the fiat amount or minimum/maximum range,
// `pm` the payment methods, `premium` the percentage over
// market, plus `network`, `layer`, `expires_at` (when it
// stops being pending), `expiration` (when the relay
// deletes it, NIP-40), `y` the platform and `z` set to
// `order`. Clients find orders with filters on those tags,
// such as `#k` for sell and `#f` for the currency.
//
// This example builds a valid kind 38383 event and one
// without the `pm` payment-method tag, and shows the
// relay-side validation helper accepting the first and
// explaining why the second is rejected.
//
// Run it from the package root:
//
//   dart run example/nip69/kind38383.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/orden_p2p.dart';

void main() {
  final author = ClavesNostr.generar();

  final valid = Evento.crear(
    author,
    kind: kindOrdenP2p,
    // The order lives in the tags; content stays empty.
    content: '',
    tags: [
      ['d', 'order-1'],
      ['k', 'sell'],
      ['f', 'USD'],
      ['s', 'pending'],
      // 100000 satoshis for between 50 and 100 dollars.
      ['amt', '100000'],
      ['fa', '50', '100'],
      ['pm', 'bank transfer'],
      ['premium', '1.5'],
      ['network', 'mainnet'],
      ['layer', 'onchain'],
      ['expires_at', '1893456000'],
      ['expiration', '1893542400'],
      ['y', 'ejemplo'],
      ['z', 'order'],
    ],
  );
  // Null means well formed (or not a NIP-69 kind).
  print('P2P order event id: ${valid.id}');
  print('valid event rejected for: '
      '${motivoOrdenP2pInvalida(valid)}');

  final invalid = Evento.crear(
    author,
    kind: kindOrdenP2p,
    content: '',
    tags: [
      ['d', 'order-2'],
      ['k', 'sell'],
      ['f', 'USD'],
      ['s', 'pending'],
      ['amt', '100000'],
      ['fa', '50', '100'],
      // No `pm` tag: nobody knows how to pay.
      ['premium', '1.5'],
      ['network', 'mainnet'],
      ['layer', 'onchain'],
      ['expires_at', '1893456000'],
      ['expiration', '1893542400'],
      ['y', 'ejemplo'],
      ['z', 'order'],
    ],
  );
  print('invalid event rejected for: '
      '${motivoOrdenP2pInvalida(invalid)}');
}
