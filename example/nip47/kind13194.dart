// NIP-47, kind 13194: a wallet service announcing itself.
//
// In Nostr Wallet Connect a wallet service publishes one
// replaceable, public info event: its capabilities in
// "content", separated by single spaces, an "encryption"
// tag with the schemes it speaks ("nip44_v2", "nip04") and
// optionally an "extensions" tag. The actual requests
// (kind 23194) and responses (kind 23195) are ephemeral
// and encrypted end to end; the relay only checks their
// shape and diffuses them to their authenticated
// recipient, never decrypting them.
//
// This example builds a kind 13194 info event, validates
// it with motivoBilleteraInvalida, and shows a malformed
// one (an unknown encryption scheme) rejected.
//
// Run it from the package root:
//
//   dart run example/nip47/kind13194.dart

import 'package:ndart/billetera.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final wallet = ClavesNostr.generar();
  final info = Evento.crear(
    wallet,
    kind: kindInfoBilletera,
    content: 'pay_invoice get_balance make_invoice',
    tags: [
      ['encryption', 'nip44_v2 nip04'],
      ['extensions', '02'],
    ],
  );
  print('kind: ${info.kind}');
  print('is wallet kind: ${esBilletera(info.kind)}');
  print('is private: ${esPrivadoBilletera(info.kind)}');
  print('rejection reason: ${motivoBilleteraInvalida(info)}');

  // An unknown scheme is not a capability the relay can
  // pass on, so the info event is rejected as malformed.
  final broken = Evento.crear(
    wallet,
    kind: kindInfoBilletera,
    content: 'pay_invoice',
    tags: [
      ['encryption', 'rot13'],
    ],
  );
  print('broken rejection reason: ${motivoBilleteraInvalida(broken)}');
}
