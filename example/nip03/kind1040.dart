// NIP-03, kind 1040: an OpenTimestamps attestation.
//
// The kind 1040 event seals another event: an `e` tag with the
// sealed event id, a `k` tag with its kind, and `content`
// holding the whole `.ots` proof file in base64. The proof
// must prove the sealed id as its sha256 digest and carry at
// least one Bitcoin attestation; a pending-only proof (a
// calendar promise, no block yet) is rejected. The relay
// parses the `.ots` for real but does not check it against
// the Bitcoin chain: that is the client's job, with its node.
//
// Run it from the package root:
//
//   dart run example/nip03/kind1040.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/ots_stamp.dart';

List<int> _varuint(int valor) {
  final bytes = <int>[];
  var v = valor;
  while (true) {
    final b = v & 0x7f;
    v >>= 7;
    if (v == 0) {
      bytes.add(b);
      return bytes;
    }
    bytes.add(b | 0x80);
  }
}

List<int> _varbytes(List<int> datos) => [..._varuint(datos.length), ...datos];

/// A minimal `.ots` proof sealing [id]: magic header,
/// version 1, sha256 digest, one append + sha256 step and a
/// Bitcoin attestation for block 810391.
String _ots(String id) {
  const magia = [
    0x00, 0x4f, 0x70, 0x65, 0x6e, 0x54, 0x69, 0x6d, // \0OpenTim
    0x65, 0x73, 0x74, 0x61, 0x6d, 0x70, 0x73, 0x00, // estamps\0
    0x00, 0x50, 0x72, 0x6f, 0x6f, 0x66, 0x00, 0xbf, // \0Proof\0..
    0x89, 0xe2, 0xe8, 0x84, 0xe8, 0x92, 0x94,
  ];
  const tagBitcoin = [0x05, 0x88, 0x96, 0x0d, 0x73, 0xd7, 0x19, 0x01];
  final bytes = <int>[
    ...magia,
    ..._varuint(1), // version
    0x08, // sha256 digest follows
    ...hexToBytes(id),
    0xf0, ..._varbytes(List.filled(32, 0xab)), // append
    0x08, // sha256
    0x00, ...tagBitcoin, ..._varbytes(_varuint(810391)),
  ];
  return base64Encode(bytes);
}

void main() {
  final claves = NostrKeys.generate();

  // The note being sealed.
  final nota = Event.create(claves, kind: 1, content: 'seal me');

  // Its kind 1040 attestation.
  final sello = Event.create(
    claves,
    kind: 1040,
    content: _ots(nota.id),
    tags: [
      ['e', nota.id],
      ['k', '1'],
    ],
  );
  print(
    'sealed kind: ${nota.kind}, '
    'valid: ${invalidOtsStampReason(sello) == null}',
  );

  // Arbitrary base64 is not an attestation.
  final falso = Event.create(
    claves,
    kind: 1040,
    content: base64Encode(utf8.encode('not a proof')),
    tags: [
      ['e', nota.id],
      ['k', '1'],
    ],
  );
  print('fake proof: ${invalidOtsStampReason(falso)}');
}
