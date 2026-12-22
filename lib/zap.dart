/// NIP-57 Lightning zaps, relay side: the kind 9734 zap
/// request goes straight to the recipient's LNURL callback
/// and is never published on relays (the handler rejects
/// it, like the NIP-59 kind 13 seal); what the relay
/// stores, broadcasts and filters by `#p`/`#e`/`#a` is the
/// kind 9735 zap receipt the LNURL server signs after
/// payment.
///
/// A well-formed receipt carries empty `content`, a single
/// `bolt11`, a single `description` (the JSON of the
/// signed 9734 zap request), a single recipient `p` and,
/// optionally, `preimage`, sender `P` and the `e`/`a`
/// copied from the request. This checks everything that
/// can be checked without leaving the relay: the bolt11
/// is bech32 with a valid checksum, its HRP amount matches
/// the request's `amount` tag, the invoice's `h` field is
/// the SHA-256 of the exact `description` and, when a
/// `preimage` is present, its SHA-256 is the invoice's
/// payment_hash (`p` field). The embedded request must be
/// a real 9734 (id and Schnorr signature verify) with a
/// single `p` equal to the receipt's, a `relays` tag with
/// ws(s) URLs where the receipt gets published, optional
/// `amount` in millisats and `lnurl` bech32 of an http(s)
/// URL, and `e`/`a` consistent with the receipt's.
/// Whether the receipt signer is the `nostrPubkey` the
/// LNURL announces and whether the invoice was really
/// paid is up to the client: the relay knows neither that
/// LNURL nor the Lightning network.
///
/// The `zap` split tag is also validated wherever it
/// appears (on the event being zapped): hex64 pubkey,
/// ws(s) relay where to look up its metadata and an
/// optional positive integer weight, with no repeated
/// pubkey. Unknown tags pass through.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'bech32.dart';
import 'event.dart';
import 'hex.dart';
import 'limits.dart';

/// Kind of the NIP-57 zap request: it goes to the LNURL
/// callback and is not published on relays.
const kindZapRequest = 9734;

/// Kind of the NIP-57 zap receipt: the LNURL server signs
/// it after payment and it is published on relays.
const kindZapReceipt = 9735;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _integer = RegExp(r'^\d+$');
const _charsetBolt11 = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

bool _hintRelay(String value) {
  if (value.isEmpty) return true; // slot for the next element
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _urlRelay(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

String _invalid(String detail) => 'invalid: $detail (NIP-57)';

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

/// The `zap` split tag on any kind: null when it is fine.
String? _zapSplitReason(Event event) {
  final seen = <String>{};
  for (final tag in _tags(event, 'zap')) {
    final weight = tag.length == 4 ? int.tryParse(tag[3]) : null;
    if (tag.length < 3 ||
        tag.length > 4 ||
        !_hex64.hasMatch(tag[1]) ||
        !_urlRelay(tag[2]) ||
        (tag.length == 4 &&
            (!_integer.hasMatch(tag[3]) || weight == null || weight <= 0))) {
      return _invalid(
        'tag zap debe ser ["zap", <pubkey hex64>, '
        '<relay ws(s)>, <peso positivo opcional>]',
      );
    }
    if (!seen.add(tag[1])) {
      return _invalid('tag zap repetido para la misma pubkey');
    }
  }
  return null;
}

/// A parsed BOLT11 invoice: amount in millisats (null when
/// the invoice carries no amount), payment_hash and
/// description_hash in hex.
typedef _Invoice = ({
  BigInt? millisats,
  String paymentHash,
  String description,
});

int _polymodBolt11(List<int> values) {
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in values) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if (((top >> i) & 1) == 1) chk ^= gen[i];
    }
  }
  return chk;
}

/// 52 bech32 characters (260 bits) -> 32 bytes in hex, with
/// the 4 padding bits zero as BOLT11 requires for the
/// `p`/`h` fields. Null when the padding is not zero.
String? _hashField(List<int> data) {
  if (data.length != 52) return null;
  final bytes = <int>[];
  var acc = 0, bits = 0;
  for (final v in data) {
    acc = (acc << 5) | v;
    bits += 5;
    while (bits >= 8) {
      bits -= 8;
      bytes.add((acc >> bits) & 0xff);
    }
  }
  if (bytes.length != 32 || (acc & ((1 << bits) - 1)) != 0) return null;
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Parses and validates the BOLT11 shape: bech32 with
/// checksum, HRP `ln<currency>[amount][m|u|n|p]`, a
/// 7-character timestamp, tagged fields and a 104-character
/// signature at the end. Requires a `p` field
/// (payment_hash) and an `h` field (description_hash), with
/// no `d` field: in a zap the description is the hash of
/// the zap request, not free text. Null when it is not a
/// well-formed zap invoice.
_Invoice? _parseBolt11(String text) {
  if (text != text.toLowerCase() && text != text.toUpperCase()) {
    return null;
  }
  final lower = text.toLowerCase();
  final sep = lower.lastIndexOf('1');
  if (sep < 3 || sep + 7 + 104 + 6 > lower.length) return null;
  final hrp = lower.substring(0, sep);
  final m = RegExp(r'^ln(bc|tb|bcrt|ltc)(\d{1,18})?([munp])?$').firstMatch(hrp);
  if (m == null || (m.group(3) != null && m.group(2) == null)) return null;
  BigInt? millisats;
  if (m.group(2) != null) {
    final amountValue = BigInt.parse(m.group(2)!);
    millisats = switch (m.group(3)) {
      'm' => amountValue * BigInt.from(100000000),
      'u' => amountValue * BigInt.from(100000),
      'n' => amountValue * BigInt.from(100),
      'p' =>
        amountValue % BigInt.from(10) == BigInt.zero
            ? amountValue ~/ BigInt.from(10)
            : null,
      _ => amountValue * BigInt.from(100000000000),
    };
    if (millisats == null || millisats <= BigInt.zero) return null;
  }
  final data = <int>[];
  for (final c in lower.substring(sep + 1).split('')) {
    final v = _charsetBolt11.indexOf(c);
    if (v < 0) return null;
    data.add(v);
  }
  final expanded = [
    ...hrp.codeUnits.map((c) => c >> 5),
    0,
    ...hrp.codeUnits.map((c) => c & 31),
  ];
  if (_polymodBolt11([...expanded, ...data]) != 1) return null;
  // Without the 6 checksum chars: timestamp (7) + fields + signature (104).
  final body = data.sublist(0, data.length - 6);
  final fieldsEnd = body.length - 104;
  String? paymentHash;
  String? descriptionHash;
  var pos = 7;
  while (pos < fieldsEnd) {
    if (pos + 3 > fieldsEnd) return null;
    final type = body[pos];
    final length = body[pos + 1] * 32 + body[pos + 2];
    final start = pos + 3;
    if (start + length > fieldsEnd) return null;
    final field = body.sublist(start, start + length);
    // BOLT11 types: p=1 payment_hash, d=13 description,
    // h=23 description_hash.
    if (type == 1) {
      if (paymentHash != null) return null;
      paymentHash = _hashField(field);
      if (paymentHash == null) return null;
    } else if (type == 23) {
      if (descriptionHash != null) return null;
      descriptionHash = _hashField(field);
      if (descriptionHash == null) return null;
    } else if (type == 13) {
      return null; // text description: not a zap invoice
    }
    pos = start + length;
  }
  if (pos != fieldsEnd || paymentHash == null || descriptionHash == null) {
    return null;
  }
  return (
    millisats: millisats,
    paymentHash: paymentHash,
    description: descriptionHash,
  );
}

/// Validates the 9734 zap request embedded in the
/// `description`: returns (request, amount in millisats or
/// null), or the rejection reason as a String.
Object _validateRequest(String descriptionHash) {
  dynamic raw;
  try {
    raw = boundedJsonDecode(descriptionHash);
  } catch (_) {
    return _invalid('tag description no es el JSON del zap request');
  }
  final request = Event.fromJson(raw);
  if (request == null || request.kind != kindZapRequest) {
    return _invalid('tag description no es un zap request kind 9734');
  }
  final signatureReason = request.validate();
  if (signatureReason != null) {
    return _invalid(
      'zap request del description no verifica: '
      '$signatureReason',
    );
  }
  // Recipient p: exactly one.
  final ps = _tags(request, 'p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      ps.single.length > 3 ||
      !_hex64.hasMatch(ps.single[1]) ||
      (ps.single.length == 3 && !_hintRelay(ps.single[2]))) {
    return _invalid(
      'zap request con un solo tag p destinatario '
      'hex64 (hint ws(s) opcional)',
    );
  }
  // relays: a single tag, with at least one ws(s) URL and no
  // repeats; that is where the LNURL server publishes the receipt.
  final relays = _tags(request, 'relays');
  if (relays.length != 1 || relays.single.length < 2) {
    return _invalid(
      'zap request con un solo tag relays con al '
      'menos un relay donde publicar el receipt',
    );
  }
  final urls = relays.single.sublist(1);
  if (urls.any((u) => !_urlRelay(u)) || urls.toSet().length != urls.length) {
    return _invalid(
      'tag relays del zap request con URLs ws(s) '
      'sin repetir',
    );
  }
  // Optional amount in millisats (+ the optional bolt11 of
  // the extended form, only its shape is validated).
  BigInt? amount;
  final amounts = _tags(request, 'amount');
  if (amounts.length > 1) {
    return _invalid('zap request con tag amount duplicado');
  }
  if (amounts.isNotEmpty) {
    final tag = amounts.single;
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_integer.hasMatch(tag[1]) ||
        tag[1].length > 18) {
      return _invalid(
        'tag amount del zap request en millisats '
        'enteros',
      );
    }
    amount = BigInt.parse(tag[1]);
    if (amount <= BigInt.zero) {
      return _invalid('tag amount del zap request debe ser positivo');
    }
    if (tag.length == 3 && _parseBolt11(tag[2]) == null) {
      return _invalid(
        'bolt11 del tag amount del zap request mal '
        'formado',
      );
    }
  }
  // Optional lnurl: bech32 with the lnurl prefix of an http(s) URL.
  final lnurls = _tags(request, 'lnurl');
  if (lnurls.length > 1) {
    return _invalid('zap request con tag lnurl duplicado');
  }
  if (lnurls.isNotEmpty) {
    final tag = lnurls.single;
    if (tag.length != 2) {
      return _invalid(
        'tag lnurl del zap request debe ser '
        '["lnurl", <bech32>]',
      );
    }
    try {
      final (hrp, bytes) = bech32Decode(tag[1]);
      final uri = Uri.tryParse(utf8.decode(bytes));
      if (hrp != 'lnurl' ||
          uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return _invalid(
          'tag lnurl del zap request no es bech32 '
          'lnurl de una URL http(s)',
        );
      }
    } catch (_) {
      return _invalid(
        'tag lnurl del zap request no es bech32 '
        'lnurl de una URL http(s)',
      );
    }
  }
  // Optional e/a, at most one of each.
  final es = _tags(request, 'e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 ||
              es.single.length > 4 ||
              !_hex64.hasMatch(es.single[1]) ||
              (es.single.length >= 3 && !_hintRelay(es.single[2])) ||
              (es.single.length == 4 &&
                  es.single[3].isNotEmpty &&
                  !_hex64.hasMatch(es.single[3]))))) {
    return _invalid(
      'zap request con a lo sumo un tag e hex64 '
      'con hints opcionales',
    );
  }
  final as = _tags(request, 'a');
  if (as.length > 1 ||
      (as.isNotEmpty &&
          (as.single.length < 2 ||
              as.single.length > 3 ||
              !_coordinate.hasMatch(as.single[1]) ||
              int.parse(_coordinate.firstMatch(as.single[1])!.group(1)!) >
                  65535 ||
              (as.single.length == 3 && !_hintRelay(as.single[2]))))) {
    return _invalid(
      'zap request con a lo sumo un tag a '
      'coordenada kind:pubkey:d con hint ws(s) opcional',
    );
  }
  return (request: request, amount: amount);
}

/// Null when the event is not a zap and carries no `zap`
/// tag, or when it is well formed; otherwise the
/// rejection reason. Kind 9734 is not validated here: the
/// handler rejects it for not being published on relays,
/// whatever its shape.
String? invalidZapReason(Event event) {
  // With no zap tag and no receipt there is nothing to
  // validate: do not scan every EVENT's tags (see Event.tagNames).
  if (event.kind != kindZapReceipt && !event.hasTag('zap')) {
    return null;
  }
  final splitReason = _zapSplitReason(event);
  if (splitReason != null) return splitReason;
  if (event.kind != kindZapReceipt) return null;

  if (event.content.isNotEmpty) {
    return _invalid('zap receipt con content vacío');
  }
  // The receipt's single required/optional tags.
  List<String>? single(String name, {required bool required}) {
    final found = _tags(event, name);
    if (found.length > 1 || (required && found.isEmpty)) {
      return null;
    }
    return found.isEmpty ? const [] : found.single;
  }

  final bolt11 = single('bolt11', required: true);
  final description = single('description', required: true);
  final p = single('p', required: true);
  final preimage = single('preimage', required: false);
  final sender = single('P', required: false);
  final e = single('e', required: false);
  final a = single('a', required: false);
  if (bolt11 == null) {
    return _invalid('zap receipt con un solo tag bolt11');
  }
  if (description == null) {
    return _invalid('zap receipt con un solo tag description');
  }
  if (p == null) {
    return _invalid('zap receipt con un solo tag p destinatario');
  }
  if (preimage == null || sender == null || e == null || a == null) {
    return _invalid(
      'zap receipt con a lo sumo un tag '
      'preimage/P/e/a de cada uno',
    );
  }
  if (bolt11.length != 2 || description.length != 2) {
    return _invalid(
      'tags bolt11/description del zap receipt '
      'deben ser [nombre, valor]',
    );
  }
  if (p.length < 2 ||
      p.length > 3 ||
      !_hex64.hasMatch(p[1]) ||
      (p.length == 3 && !_hintRelay(p[2]))) {
    return _invalid(
      'tag p del zap receipt debe ser pubkey hex64 '
      'con hint ws(s) opcional',
    );
  }
  if (sender.isNotEmpty &&
      (sender.length != 2 || !_hex64.hasMatch(sender[1]))) {
    return _invalid(
      'tag P del zap receipt debe ser la pubkey '
      'hex64 del remitente',
    );
  }
  if (e.isNotEmpty &&
      (e.length < 2 ||
          e.length > 4 ||
          !_hex64.hasMatch(e[1]) ||
          (e.length >= 3 && !_hintRelay(e[2])) ||
          (e.length == 4 && e[3].isNotEmpty && !_hex64.hasMatch(e[3])))) {
    return _invalid(
      'tag e del zap receipt debe ser id hex64 '
      'con hints opcionales',
    );
  }
  if (a.isNotEmpty &&
      (a.length < 2 ||
          a.length > 3 ||
          !_coordinate.hasMatch(a[1]) ||
          int.parse(_coordinate.firstMatch(a[1])!.group(1)!) > 65535 ||
          (a.length == 3 && !_hintRelay(a[2])))) {
    return _invalid(
      'tag a del zap receipt debe ser coordenada '
      'kind:pubkey:d con hint ws(s) opcional',
    );
  }
  if (preimage.isNotEmpty &&
      (preimage.length != 2 || !_hex64.hasMatch(preimage[1]))) {
    return _invalid(
      'tag preimage del zap receipt debe ser '
      'hex64',
    );
  }

  // The invoice: BOLT11 shape, h = sha256(description) and,
  // with a preimage, sha256(preimage) = payment_hash.
  final invoice = _parseBolt11(bolt11[1]);
  if (invoice == null) {
    return _invalid(
      'tag bolt11 no es una factura BOLT11 de zap '
      'bien formada (bech32, campos p/h)',
    );
  }
  final descriptionHash = sha256
      .convert(utf8.encode(description[1]))
      .toString();
  if (invoice.description != descriptionHash) {
    return _invalid(
      'el description_hash de la factura no es el '
      'SHA-256 del tag description',
    );
  }
  if (preimage.isNotEmpty &&
      sha256.convert(hexToBytes(preimage[1])).toString() !=
          invoice.paymentHash) {
    return _invalid(
      'el SHA-256 del preimage no es el '
      'payment_hash de la factura',
    );
  }

  // The embedded request and its consistency with the receipt.
  final validated = _validateRequest(description[1]);
  if (validated is String) return validated;
  final (:request, :amount) = validated as ({Event request, BigInt? amount});
  if (_tags(request, 'p').single[1] != p[1]) {
    return _invalid(
      'el tag p del receipt no coincide con el '
      'destinatario del zap request',
    );
  }
  if (sender.isNotEmpty && sender[1] != request.pubkey) {
    return _invalid(
      'el tag P del receipt no es el autor del '
      'zap request',
    );
  }
  final eRequest = _tags(request, 'e');
  if ((e.isEmpty) != eRequest.isEmpty ||
      (e.isNotEmpty && e[1] != eRequest.single[1])) {
    return _invalid(
      'el tag e del receipt no coincide con el '
      'del zap request',
    );
  }
  final aRequest = _tags(request, 'a');
  if ((a.isEmpty) != aRequest.isEmpty ||
      (a.isNotEmpty && a[1] != aRequest.single[1])) {
    return _invalid(
      'el tag a del receipt no coincide con el '
      'del zap request',
    );
  }
  if (amount != null && invoice.millisats != amount) {
    return _invalid(
      'el monto de la factura '
      '(${invoice.millisats} millisats) no coincide con el '
      'tag amount del zap request ($amount)',
    );
  }
  return null;
}
