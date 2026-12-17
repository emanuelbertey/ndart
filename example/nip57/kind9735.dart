// NIP-57, kind 9735: a Lightning zap receipt.
//
// The zap request (kind 9734) never touches a relay: the
// sender's client sends it to the recipient's LNURL
// callback, gets a BOLT11 invoice back, pays it, and the
// LNURL server then signs and publishes this receipt. The
// receipt has empty content and carries the paid `bolt11`
// invoice, the `description` (the exact JSON of the signed
// 9734 request), the recipient in `p`, and optionally the
// sender in `P`, the zapped event in `e`/`a` and the
// payment `preimage`.
//
// A relay can check a lot without knowing Lightning: the
// invoice is bech32 with a valid checksum, its amount
// matches the request's `amount` tag, its `h` field is the
// SHA-256 of the `description`, and the `preimage` hashes
// to the invoice's payment_hash. This example builds a
// request, a matching invoice (with a filler Lightning
// signature, which the relay does not check) and a valid
// receipt, then shows the relay-side validation helper
// accepting it and explaining why a receipt whose
// `description` was tampered with is rejected.
//
// Run it from the package root:
//
//   dart run example/nip57/kind9735.dart

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/zap.dart';

const _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

List<int> _to5Bits(List<int> bytes) {
  var acc = 0, bits = 0;
  final out = <int>[];
  for (final b in bytes) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.add((acc >> bits) & 31);
    }
  }
  if (bits > 0) out.add((acc << (5 - bits)) & 31);
  return out;
}

// A zap invoice: HRP with the amount, timestamp, the `p`
// (payment_hash) and `h` (description_hash) fields, and a
// filler signature.
String _bolt11(String hrp, String description, List<int> preimage) {
  final paymentHash = sha256.convert(preimage).bytes;
  final descriptionHash = sha256.convert(utf8.encode(description)).bytes;
  List<int> field(int type, List<int> data5) =>
      [type, data5.length ~/ 32, data5.length % 32, ...data5];
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final data = <int>[
    for (var i = 6; i >= 0; i--) (ts >> (5 * i)) & 31,
    ...field(1, _to5Bits(paymentHash)),
    ...field(23, _to5Bits(descriptionHash)),
    ...List.filled(104, 0),
  ];
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in [
    ...hrp.codeUnits.map((c) => c >> 5),
    0,
    ...hrp.codeUnits.map((c) => c & 31),
    ...data,
    0,
    0,
    0,
    0,
    0,
    0,
  ]) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if (((top >> i) & 1) == 1) chk ^= gen[i];
    }
  }
  final checksum = List.generate(6, (i) => ((chk ^ 1) >> (5 * (5 - i))) & 31);
  return '${hrp}1${[...data, ...checksum].map((v) => _charset[v]).join()}';
}

void main() {
  final sender = NostrKeys.generate();
  final recipient = NostrKeys.generate();
  final lnurlServer = NostrKeys.generate();

  // The note being zapped, with zap splits: the recipient
  // shares with a co-author, weights 2 and 1.
  final coAuthor = NostrKeys.generate();
  final note = Event.create(
    recipient,
    kind: 1,
    content: 'A relay in Dart, zaps welcome.',
    tags: [
      ['zap', recipient.publicKey, 'wss://relay.ejemplo.com', '2'],
      ['zap', coAuthor.publicKey, 'wss://relay.ejemplo.com', '1'],
    ],
  );
  print('note with zap splits rejected for: '
      '${invalidZapReason(note)}');

  // The 9734 request: 1000 millisats to the recipient for
  // the note, receipt to be published on the named relay.
  final request = Event.create(
    sender,
    kind: kindZapRequest,
    content: 'Nice relay!',
    tags: [
      ['relays', 'wss://relay.ejemplo.com'],
      ['amount', '1000'],
      ['p', recipient.publicKey],
      ['e', note.id],
    ],
  );
  final description = jsonEncode(request.toJson());

  // lnbc10n = 1000 millisats, matching the amount tag.
  final preimage = List.generate(32, (i) => i + 1);
  final invoice = _bolt11('lnbc10n', description, preimage);

  Event receipt(String desc) => Event.create(
        lnurlServer,
        kind: kindZapReceipt,
        content: '',
        tags: [
          ['bolt11', invoice],
          ['description', desc],
          ['p', recipient.publicKey],
          ['P', sender.publicKey],
          ['e', note.id],
          ['preimage', bytesToHex(preimage)],
        ],
      );

  final valid = receipt(description);
  // Null means well formed (or not a NIP-57 event).
  print('zap receipt event id: ${valid.id}');
  print('valid receipt rejected for: ${invalidZapReason(valid)}');

  // Tampering with the description breaks its hash in the
  // invoice, so the relay rejects the receipt.
  final tampered = receipt(description.replaceAll('Nice', 'NICE'));
  print('tampered receipt rejected for: '
      '${invalidZapReason(tampered)}');
}
