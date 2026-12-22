/// NIP-61 nutzaps, relay side: a nutzap is a P2PK Cashu token
/// where the payment itself is the receipt. The relay does
/// not talk to the mint, does not verify DLEQ against its
/// keyset and does not know whether the proof was already
/// spent (that belongs to the redeeming client and the
/// observer, as the spec says): it validates the shape so a
/// broken 9321 — a proof without a P2PK lock, locks mixed
/// across different keys, no recipient, no mint — is neither
/// stored nor broadcast as if it were redeemable money.
///
/// Kind 10019 (replaceable, generic NIP-01 replacement): how
/// to send ecash to the author. At least one ws(s) `relay`
/// where they read nutzaps, at least one http(s) `mint` they
/// accept (with optional base units as markers: `sat`,
/// `usd`, …) and exactly one P2PK `pubkey`: the NIP-60
/// wallet key, never the author's Nostr identity (a MUST in
/// the spec). Accepted as x-only hex64 — the client prepends
/// `02` when locking, as the spec requires — or already
/// prefixed with `02` (66 hex), which is how some clients
/// publish it. Empty `content`.
///
/// Kind 9321: the nutzap. One or more `proof` tags, each a
/// Cashu proof in JSON: positive integer `amount`, keyset
/// `id` (hex16, or hex66 starting `01` for v2 keysets),
/// compressed point `C` and a NUT-11 P2PK `secret` (a list
/// whose first element is `P2PK` and whose second is an
/// object with a hex64 `nonce` and `data` holding `02`
/// followed by hex64), with a well-formed optional `dleq`
/// when present (the spec example does not carry one, so it
/// is not required). All proofs locked to the same key:
/// mixing locks would inflate the amount the recipient can
/// redeem. No repeated proof (the same `secret`/`C` counted
/// twice). Exactly one `u` with the mint's http(s) URL,
/// exactly one `p` with the recipient, optional `unit`
/// (without the tag it means `sat`), at most one `e` to the
/// nutzapped event (optional ws(s) hint) and/or one `a` to
/// its addressable coordinate, and optional `k` with the
/// nutzapped kind (with an `a`, it must match). `content` is
/// the optional comment.
///
/// Redemption is recorded with the NIP-60 history 7376: the
/// public `redeemed` `e` plus the sender's `p` (cashu.dart
/// lets that through). Whether the mint is one of the
/// recipient's 10019 mints and the lock is their `pubkey`
/// is checked by the observing client: the relay does not
/// tie the 9321 to a 10019 it may not have stored or may
/// hold outdated.
///
/// Unknown tags pass through (`alt`, `t`, … are validated by
/// their own NIPs), as in the rest of the validators.
library;

import 'event.dart';
import 'limits.dart';

/// Kind 10019: how to send ecash to the author (relays,
/// accepted mints and the P2PK wallet pubkey).
const kindInfoNutzap = 10019;

/// Kind 9321: a nutzap, P2PK-locked Cashu proofs sent to a
/// recipient.
const kindNutzap = 9321;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _noSpaces = RegExp(r'^\S+$');
final _unit = RegExp(r'^[a-z][a-z0-9_-]*$');
final _keysetId = RegExp(r'^([0-9a-f]{16}|01[0-9a-f]{64})$');
final _compressedPoint = RegExp(r'^0[23][0-9a-f]{64}$');
final _canonicalKind = RegExp(r'^(0|[1-9]\d*)$');

String _invalid(String detail) => 'invalid: $detail (NIP-61)';

bool _url(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      schemes.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      _noSpaces.hasMatch(value);
}

String? _p2pkKey(String value) {
  if (_hex64.hasMatch(value)) return value;
  if (value.length == 66 &&
      value.startsWith('02') &&
      _hex64.hasMatch(value.substring(2))) {
    return value.substring(2);
  }
  return null;
}

(String?, String?) _proofLock(dynamic proof) {
  if (proof is! Map) {
    return (null, _invalid('tag proof debe ser un objeto JSON Cashu'));
  }
  for (final field in proof.keys) {
    if (!{'amount', 'id', 'secret', 'C', 'dleq'}.contains(field)) {
      return (
        null,
        _invalid(
          'proof con campo "$field" desconocido: un proof '
          'de nutzap lleva amount/id/secret/C y dleq opcional; '
          'un witness es de gasto, no de nutzap',
        ),
      );
    }
  }
  final amount = proof['amount'];
  if (amount is! int || amount <= 0) {
    return (null, _invalid('proof amount debe ser entero positivo'));
  }
  final id = proof['id'];
  if (id is! String || !_keysetId.hasMatch(id)) {
    return (
      null,
      _invalid('proof id debe ser el keyset id hex16 (o hex66 01… v2)'),
    );
  }
  final c = proof['C'];
  if (c is! String || !_compressedPoint.hasMatch(c)) {
    return (null, _invalid('proof C debe ser punto comprimido 02/03 + hex64'));
  }
  final dleq = proof['dleq'];
  if (dleq != null) {
    if (dleq is! Map ||
        dleq.length != 3 ||
        !['e', 's', 'r'].every(
          (k) => dleq[k] is String && _hex64.hasMatch(dleq[k] as String),
        )) {
      return (
        null,
        _invalid('proof dleq debe ser {"e","s","r"} en hex64 (NUT-12)'),
      );
    }
  }
  final secret = proof['secret'];
  if (secret is! String) {
    return (null, _invalid('proof secret debe ser string'));
  }
  dynamic decodedSecret;
  try {
    decodedSecret = boundedJsonDecode(secret);
  } catch (_) {
    decodedSecret = null;
  }
  if (decodedSecret is! List ||
      decodedSecret.length != 2 ||
      decodedSecret[0] != 'P2PK' ||
      decodedSecret[1] is! Map) {
    return (
      null,
      _invalid(
        'proof secret debe ser P2PK de NUT-11: '
        '["P2PK",{"nonce":<hex64>,"data":"02<hex64>"}]; sin lock '
        'lo gasta cualquiera que lo lea',
      ),
    );
  }
  final secretData = decodedSecret[1] as Map;
  final nonce = secretData['nonce'];
  if (nonce is! String || !_hex64.hasMatch(nonce)) {
    return (null, _invalid('secret P2PK nonce debe ser hex64'));
  }
  final data = secretData['data'];
  if (data is! String ||
      !data.startsWith('02') ||
      !_hex64.hasMatch(data.substring(2))) {
    return (
      null,
      _invalid(
        'secret P2PK data debe ser "02" + hex64: la clave '
        'del 10019 del destinatario con el prefijo de la spec',
      ),
    );
  }
  final tags = secretData['tags'];
  if (tags != null &&
      (tags is! List ||
          tags.any(
            (t) =>
                t is! List ||
                t.isEmpty ||
                t.any((v) => v is! String || v.isEmpty),
          ))) {
    return (
      null,
      _invalid('secret P2PK tags debe ser lista de listas de strings'),
    );
  }
  for (final field in secretData.keys) {
    if (!{'nonce', 'data', 'tags'}.contains(field)) {
      return (null, _invalid('secret P2PK con campo "$field" desconocido'));
    }
  }
  return (data, null);
}

/// Returns null when [event] is not a NIP-61 kind or is
/// well formed; otherwise the rejection reason. Checks the
/// `relay`/`mint`/`pubkey` tags on the info event (10019)
/// and the P2PK-locked `proof` tags, `u`, `p`, `unit`, `e`,
/// `a` and `k` on the nutzap (9321), as described in the
/// library documentation.
String? invalidNutzapReason(Event event) {
  if (event.kind != kindInfoNutzap && event.kind != kindNutzap) {
    return null;
  }
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];

  if (event.kind == kindInfoNutzap) {
    if (event.content.isNotEmpty) {
      return _invalid(
        'info kind 10019 con content vacío: relays, '
        'mints y pubkey P2PK van en tags',
      );
    }
    final relays = tags('relay');
    if (relays.isEmpty) {
      return _invalid(
        'info kind 10019 sin tag relay: no dice dónde '
        'lee los nutzaps',
      );
    }
    final seenRelays = <String>{};
    for (final tag in relays) {
      if (tag.length != 2 || !_url(tag[1], {'ws', 'wss'})) {
        return _invalid('tag relay de 10019 debe ser ["relay", <ws(s)>]');
      }
      if (!seenRelays.add(tag[1])) {
        return _invalid('tag relay repetido en 10019: ${tag[1]}');
      }
    }
    final mints = tags('mint');
    if (mints.isEmpty) {
      return _invalid(
        'info kind 10019 sin tag mint: no acepta '
        'ningún mint, no hay cómo nutzapearle',
      );
    }
    final seenMints = <String>{};
    for (final tag in mints) {
      if (tag.length < 2 || !_url(tag[1], {'http', 'https'})) {
        return _invalid(
          'tag mint de 10019 debe ser ["mint", <http(s)>, '
          '<unidad>…] con la URL del mint',
        );
      }
      if (!seenMints.add(tag[1])) {
        return _invalid('tag mint repetido en 10019: ${tag[1]}');
      }
      final units = <String>{};
      for (final unit in tag.sublist(2)) {
        if (!_unit.hasMatch(unit)) {
          return _invalid(
            'unidad "$unit" del tag mint debe ser '
            'token en minúscula (sat, usd, …)',
          );
        }
        if (!units.add(unit)) {
          return _invalid('unidad "$unit" repetida en tag mint');
        }
      }
    }
    final pubkeys = tags('pubkey');
    if (pubkeys.length != 1 || pubkeys.single.length != 2) {
      return _invalid(
        'info kind 10019 exige exactamente un tag '
        'pubkey con la clave P2PK de la billetera',
      );
    }
    final key = _p2pkKey(pubkeys.single[1]);
    if (key == null) {
      return _invalid(
        'tag pubkey de 10019 debe ser hex64 x-only '
        '(o "02" + hex64 ya prefijada)',
      );
    }
    if (key == event.pubkey) {
      return _invalid(
        'tag pubkey de 10019 es la identidad Nostr '
        'del autor: la spec exige la clave exclusiva de la '
        'billetera NIP-60, nunca la principal',
      );
    }
    return null;
  }

  final proofs = tags('proof');
  if (proofs.isEmpty) {
    return _invalid('nutzap kind 9321 sin tag proof: no lleva plata');
  }
  String? lock;
  final secrets = <String>{};
  final points = <String>{};
  for (final tag in proofs) {
    if (tag.length != 2) {
      return _invalid('tag proof debe ser ["proof", <proof JSON>]');
    }
    dynamic proof;
    try {
      proof = boundedJsonDecode(tag[1]);
    } catch (_) {
      proof = null;
    }
    final (lockProof, reason) = _proofLock(proof);
    if (reason != null) return reason;
    if (lock == null) {
      lock = lockProof;
    } else if (lock != lockProof) {
      return _invalid(
        'proofs lockeados a claves P2PK distintas: '
        'el destinatario solo puede cobrar los de su clave, '
        'mezclar locks infla el monto',
      );
    }
    final map = proof as Map;
    if (!secrets.add(map['secret'] as String) ||
        !points.add(map['C'] as String)) {
      return _invalid(
        'proof repetido en nutzap 9321: el mismo '
        'proof contado dos veces infla el monto',
      );
    }
  }

  final us = tags('u');
  if (us.length != 1 ||
      us.single.length != 2 ||
      !_url(us.single[1], {'http', 'https'})) {
    return _invalid(
      'nutzap kind 9321 exige exactamente un tag u '
      'con la URL http(s) del mint, tal cual figura en el 10019',
    );
  }
  final ps = tags('p');
  if (ps.length != 1 ||
      ps.single.length != 2 ||
      !_hex64.hasMatch(ps.single[1])) {
    return _invalid(
      'nutzap kind 9321 exige exactamente un tag p '
      'hex64 con el destinatario',
    );
  }
  final units = tags('unit');
  if (units.length > 1 ||
      (units.isNotEmpty &&
          (units.single.length != 2 || !_unit.hasMatch(units.single[1])))) {
    return _invalid(
      'tag unit de nutzap debe ser a lo sumo uno, '
      '["unit", <token en minúscula>]; sin tag vale sat',
    );
  }
  final es = tags('e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 ||
              es.single.length > 3 ||
              !_hex64.hasMatch(es.single[1]) ||
              (es.single.length == 3 &&
                  es.single[2].isNotEmpty &&
                  !_url(es.single[2], {'ws', 'wss'}))))) {
    return _invalid(
      'tag e de nutzap debe ser a lo sumo uno, '
      '["e", <id hex64>, <hint ws(s)>?] del evento nutzapeado',
    );
  }
  int? coordinateKind;
  final as_ = tags('a');
  if (as_.length > 1) {
    return _invalid('tag a de nutzap debe ser a lo sumo uno');
  }
  if (as_.isNotEmpty) {
    final tag = as_.single;
    final parts = tag.length >= 2 ? tag[1].split(':') : const <String>[];
    final kind = parts.isNotEmpty && _canonicalKind.hasMatch(parts[0])
        ? int.parse(parts[0])
        : null;
    final addressable =
        kind != null &&
        (kind == 0 ||
            kind == 3 ||
            (kind >= 10000 && kind < 20000) ||
            (kind >= 30000 && kind < 40000));
    if (tag.length < 2 ||
        tag.length > 3 ||
        parts.length < 3 ||
        !addressable ||
        !_hex64.hasMatch(parts[1]) ||
        (tag.length == 3 &&
            tag[2].isNotEmpty &&
            !_url(tag[2], {'ws', 'wss'}))) {
      return _invalid(
        'tag a de nutzap debe ser ["a", '
        '"<kind reemplazable/direccionable>:<pubkey hex64>:<d>", '
        '<hint ws(s)>?]',
      );
    }
    coordinateKind = kind;
  }
  final ks = tags('k');
  if (ks.length > 1 ||
      (ks.isNotEmpty &&
          (ks.single.length != 2 || !_canonicalKind.hasMatch(ks.single[1])))) {
    return _invalid(
      'tag k de nutzap debe ser a lo sumo uno, '
      '["k", <kind nutzapeado>]',
    );
  }
  if (ks.isNotEmpty && es.isEmpty && as_.isEmpty) {
    return _invalid(
      'tag k de nutzap sin e ni a: no dice qué '
      'evento se nutzapea',
    );
  }
  if (ks.isNotEmpty &&
      coordinateKind != null &&
      int.parse(ks.single[1]) != coordinateKind) {
    return _invalid(
      'tag k "${ks.single[1]}" no coincide con el '
      'kind $coordinateKind de la coordenada a nutzapeada',
    );
  }
  return null;
}
