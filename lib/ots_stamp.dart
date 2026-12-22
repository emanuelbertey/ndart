/// NIP-03, relay side: OpenTimestamps attestation,
/// kind 1040. The event seals another one: an `e` tag
/// with the sealed event id (plus an optional ws(s)
/// relay hint), a `k` tag with its kind, and `content`
/// holding the whole `.ots` file in base64. The spec
/// requires (MUST) the proof to prove the `e` tag id
/// as its digest and the `.ots` to contain at least
/// one Bitcoin attestation; a single attestation with
/// no pending ones is only a SHOULD, so a proof with
/// pending attestations next to the Bitcoin one is
/// still accepted, but a pending-only proof (a
/// calendar promise, no block yet) does not meet the
/// MUST and is rejected.
///
/// The `.ots` is really parsed here (31-byte magic
/// header, version 1, sha256 hash equal to the sealed
/// id, and the full operation/attestation tree, with
/// no trailing bytes); base64 that merely decodes is
/// not enough: arbitrary base64 with an `e` tag is not
/// an attestation. What the relay does not do is check
/// the attestation against the Bitcoin chain (it has
/// no node and downloads nothing): whether the
/// commitment reaches the Merkle root of the declared
/// block is verified by the client with its own node,
/// as in the spec. Unknown tags pass through; the
/// event is served by `#e`/`#k` like any other.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'event.dart';
import 'hex.dart';

String _invalid(String detail) => 'invalid: $detail (NIP-03)';

bool _isRelayHint(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Magic header of the `.ots` format (31 bytes).
const _otsMagic = [
  0x00, 0x4f, 0x70, 0x65, 0x6e, 0x54, 0x69, 0x6d, // \0OpenTim
  0x65, 0x73, 0x74, 0x61, 0x6d, 0x70, 0x73, 0x00, // estamps\0
  0x00, 0x50, 0x72, 0x6f, 0x6f, 0x66, 0x00, 0xbf, // \0Proof\0..
  0x89, 0xe2, 0xe8, 0x84, 0xe8, 0x92, 0x94,
];

/// Bitcoin block attestation tag (8 bytes).
const _tagBitcoin = [0x05, 0x88, 0x96, 0x0d, 0x73, 0xd7, 0x19, 0x01];

/// Tree operations without an operand (hashes, reverse,
/// hexlify) and with a varbytes operand (append/prepend).
const _opsWithoutOperand = {0x02, 0x03, 0x08, 0x67, 0xf2, 0xf3};
const _opsWithOperand = {0xf0, 0xf1};

/// Cap on tree nodes/depth: a real proof has dozens of
/// operations; without a cap, 128 KiB of 0xff/operation
/// bytes in content would recurse the parser without limit
/// on the main thread.
const _maxNodes = 10000;
const _maxDepth = 256;

/// Sequential `.ots` reader: every out-of-range or
/// malformed read returns null and the validator rejects
/// with the reason of the step that failed.
class _Reader {
  _Reader(this.bytes);
  final Uint8List bytes;
  var pos = 0;
  var nodes = 0;
  var bitcoinAttestations = 0;

  int? byte() => pos < bytes.length ? bytes[pos++] : null;

  /// LEB128 variable integer (7 bits per byte, continuation
  /// MSB), in its minimal form: an encoding with extra
  /// bytes is not what an OTS client writes and is rejected.
  int? varuint() {
    var value = 0;
    var shift = 0;
    while (true) {
      final b = byte();
      if (b == null || shift > 56) return null;
      // Without overflowing the 64-bit int with a hand-made
      // varuint (real heights/lengths are small).
      if (shift == 56 && (b & 0x7f) > 1) return null;
      value |= (b & 0x7f) << shift;
      shift += 7;
      if (b & 0x80 == 0) break;
    }
    // Minimal form: the last group cannot be zero when
    // there was a continuation (that would be an extra byte).
    if (shift > 7 && value >> (shift - 7) == 0) {
      return null;
    }
    return value;
  }

  Uint8List? take(int n) {
    if (n < 0 || pos + n > bytes.length) return null;
    final part = Uint8List.sublistView(bytes, pos, pos + n);
    pos += n;
    return part;
  }

  /// varbytes: length varuint + bytes.
  Uint8List? varbytes() {
    final length = varuint();
    if (length == null) return null;
    return take(length);
  }

  bool _matches(List<int> expected) {
    final part = take(expected.length);
    if (part == null) return false;
    for (var i = 0; i < expected.length; i++) {
      if (part[i] != expected[i]) return false;
    }
    return true;
  }

  /// Attestation: the 0x00 was already read; the 8-byte tag
  /// and the varbytes payload follow. The Bitcoin one carries
  /// the block height as a varuint and nothing else.
  bool attestation() {
    final tag = take(8);
    if (tag == null) return false;
    final payload = varbytes();
    if (payload == null || payload.length > 8192) return false;
    var isBitcoin = true;
    for (var i = 0; i < 8; i++) {
      if (tag[i] != _tagBitcoin[i]) isBitcoin = false;
    }
    if (isBitcoin) {
      final payloadReader = _Reader(payload);
      final height = payloadReader.varuint();
      if (height == null ||
          height == 0 ||
          payloadReader.pos != payload.length) {
        return false;
      }
      bitcoinAttestations++;
    }
    return true;
  }

  /// One tree item: an attestation (0x00) or an operation
  /// followed by its subtree.
  bool item(int depth) {
    if (++nodes > _maxNodes || depth > _maxDepth) {
      return false;
    }
    final tag = byte();
    if (tag == null) return false;
    if (tag == 0x00) return attestation();
    if (_opsWithOperand.contains(tag)) {
      final operand = varbytes();
      if (operand == null || operand.isEmpty || operand.length > 4096) {
        return false;
      }
    } else if (!_opsWithoutOperand.contains(tag)) {
      return false;
    }
    return tree(depth + 1);
  }

  /// Timestamp tree: non-final items marked with 0xff and
  /// one final item without a mark.
  bool tree(int depth) {
    while (pos < bytes.length && bytes[pos] == 0xff) {
      pos++;
      if (!item(depth)) return false;
    }
    return item(depth);
  }
}

/// Reason when the base64 `.ots` is not a valid proof for
/// [sealedId]; null when it is.
String? _invalidProofReason(String content, String sealedId) {
  if (content.isEmpty) {
    return _invalid('kind 1040 sin prueba .ots en content');
  }
  Uint8List bytes;
  try {
    bytes = base64Decode(content);
  } on FormatException {
    return _invalid('content no es base64 válido');
  }
  // Canonical base64: no blanks or line breaks and exact
  // padding, as an OTS client writes it; Dart's decoder
  // accepts variants that must not slip in here as if they
  // were the file.
  if (base64Encode(bytes) != content) {
    return _invalid('content no es base64 canónico del .ots');
  }
  final reader = _Reader(bytes);
  if (!reader._matches(_otsMagic)) {
    return _invalid(
      'content no es un archivo .ots '
      '(cabecera mágica ausente)',
    );
  }
  if (reader.varuint() != 1) {
    return _invalid('.ots de versión no soportada (solo 1)');
  }
  // The sealed digest is the event id: a sha256 hash
  // (0x08) of 32 bytes identical to the e tag. Another
  // algorithm or digest proves something else, not this
  // event.
  if (reader.byte() != 0x08) {
    return _invalid(
      'el digest del .ots no es sha256: no '
      'prueba el id del tag e',
    );
  }
  final digest = reader.take(32);
  if (digest == null || bytesToHex(digest) != sealedId) {
    return _invalid(
      'el digest del .ots no es el id del '
      'tag e',
    );
  }
  if (!reader.tree(0)) {
    return _invalid('árbol de la prueba .ots mal formado');
  }
  if (reader.pos != bytes.length) {
    return _invalid('bytes sobrantes al final del .ots');
  }
  if (reader.bitcoinAttestations == 0) {
    return _invalid(
      'la prueba .ots no contiene ninguna '
      'atestación de Bitcoin (solo pendientes no alcanza)',
    );
  }
  return null;
}

/// Returns the rejection reason when [event] is a
/// malformed kind 1040 OpenTimestamps attestation, or
/// null when it is not kind 1040 or is well formed:
/// exactly one `e` tag with the sealed event id in
/// lowercase hex64 (and an optional ws(s) relay hint),
/// exactly one `k` tag with the sealed kind in plain
/// decimal, and `content` holding a canonical-base64
/// `.ots` proof (version 1) whose sha256 digest is the
/// sealed id and whose tree carries at least one
/// Bitcoin attestation. The reason is a ready-to-send
/// `invalid: ... (NIP-03)` string.
String? invalidOtsStampReason(Event event) {
  if (event.kind != 1040) return null;

  String? sealedId;
  var kinds = 0;
  for (final tag in event.tags) {
    if (tag.isEmpty) continue;
    if (tag[0] == 'e') {
      if (sealedId != null) {
        return _invalid(
          'kind 1040 sella un solo evento: '
          'tag e duplicado',
        );
      }
      if (tag.length < 2 || tag.length > 3) {
        return _invalid(
          'tag e debe ser ["e", <id>, '
          '<relay hint?>]',
        );
      }
      if (!isLowercaseHex(tag[1], 64)) {
        return _invalid(
          'id sellado en tag e debe ser '
          'hex64 en minúscula',
        );
      }
      if (tag.length == 3 && !_isRelayHint(tag[2])) {
        return _invalid(
          'relay hint de e no es una URL '
          'ws(s) válida',
        );
      }
      sealedId = tag[1];
    } else if (tag[0] == 'k') {
      kinds++;
      if (kinds > 1) {
        return _invalid('tag k duplicado en kind 1040');
      }
      if (tag.length != 2) {
        return _invalid('tag k debe ser ["k", <kind>]');
      }
      final kind = int.tryParse(tag[1]);
      if (kind == null ||
          kind < 0 ||
          kind > 99999 ||
          kind.toString() != tag[1]) {
        return _invalid(
          'tag k debe ser el kind del evento '
          'sellado, decimal sin ceros de más',
        );
      }
    }
  }
  if (sealedId == null) {
    return _invalid('kind 1040 sin tag e del evento sellado');
  }
  if (kinds == 0) {
    return _invalid('kind 1040 sin tag k del kind sellado');
  }
  return _invalidProofReason(event.content, sealedId);
}
