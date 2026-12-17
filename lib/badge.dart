/// NIP-58 badges, relay side: the issuer's addressable
/// definition kind 30009 (unique `d`, optional
/// `name`/`description`/`image`/`thumb` with a URL and
/// `widthxheight` dimensions), the award kind 8 (exactly one
/// `a` tag pointing at the 30009 definition and one or more
/// awarded `p` tags), and profile display kind 10008 / set
/// kind 30008 (ordered, consecutive `a` definition + `e` award
/// pairs; in 10008 a lone `a` may also reference a whole 30008
/// set). The set's `d` and the NIP-51 list shape are validated
/// by lists.dart; this file covers what is specific to
/// badges. Only the definition's issuer may sign the award
/// (the pubkey in the `a` coordinate must be the kind 8
/// author): otherwise anyone could award someone else's
/// badge. The definition and award do not need to be stored
/// on this relay: they may live on another one.
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _dimensions = RegExp(r'^[1-9]\d*x[1-9]\d*$');

bool _isHttpUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

bool _isValidHint(List<String> tag) {
  if (tag.length < 3 || tag[2].isEmpty) return true;
  final uri = Uri.tryParse(tag[2]);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Parsed `kind:pubkey:d` coordinate, or null if it is not
/// valid (the `d` may contain ':'; here it must also be
/// non-empty).
({int kind, String pubkey, String d})? _coordinate(String value) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0) return null;
  final kind = int.tryParse(value.substring(0, i1));
  final pubkey = value.substring(i1 + 1, i2);
  final d = value.substring(i2 + 1);
  if (kind == null || !_hex64.hasMatch(pubkey) || d.isEmpty) return null;
  return (kind: kind, pubkey: pubkey, d: d);
}

/// Null if the event is well formed (or is not a badge event);
/// otherwise the rejection reason. Covers the definition
/// (kind 30009: exactly one non-empty `d`, no duplicated
/// `name`/`description`/`image`, http(s) image and thumb URLs
/// with optional `widthxheight` dimensions), the award
/// (kind 8: exactly one `a` to a 30009 definition signed by
/// the same issuer, at least one distinct awarded `p`, ws(s)
/// relay hints) and profile display / sets (kinds 10008 and
/// 30008: consecutive `a` definition + `e` award pairs with
/// no repeats; only 10008 may carry a lone `a` to a 30008
/// set). Any other kind returns null.
String? invalidBadgeReason(Event event) {
  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  switch (event.kind) {
    case 30009:
      final ds = tags('d');
      if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
        return 'invalid: definición de insignia kind 30009 exige '
            'exactamente un tag d no vacío (NIP-58)';
      }
      for (final name in ['name', 'description']) {
        final found = tags(name);
        if (found.length > 1) {
          return 'invalid: tag $name duplicado en definición '
              'de insignia (NIP-58)';
        }
        if (found.isNotEmpty &&
            (found.single.length < 2 || found.single[1].trim().isEmpty)) {
          return 'invalid: tag $name vacío en definición de '
              'insignia (NIP-58)';
        }
      }
      final images = tags('image');
      if (images.length > 1) {
        return 'invalid: tag image duplicado en definición de '
            'insignia (NIP-58)';
      }
      for (final tag in [...images, ...tags('thumb')]) {
        if (tag.length < 2 || !_isHttpUrl(tag[1])) {
          return 'invalid: tag ${tag[0]} de insignia no es URL '
              'http(s) (NIP-58)';
        }
        if (tag.length >= 3 &&
            tag[2].isNotEmpty &&
            !_dimensions.hasMatch(tag[2])) {
          return 'invalid: dimensiones de ${tag[0]} de insignia '
              'deben ser anchoxalto (NIP-58)';
        }
      }
      return null;

    case 8:
      final as = tags('a');
      if (as.length != 1 || as.single.length < 2) {
        return 'invalid: premio kind 8 exige exactamente un tag '
            'a a la definición (NIP-58)';
      }
      final coordinate = _coordinate(as.single[1]);
      if (coordinate == null || coordinate.kind != 30009) {
        return 'invalid: tag a del premio no es coordenada '
            '30009:emisor:d (NIP-58)';
      }
      if (coordinate.pubkey != event.pubkey) {
        return 'invalid: el premio kind 8 solo lo firma el '
            'emisor de la definición (NIP-58)';
      }
      if (!_isValidHint(as.single)) {
        return 'invalid: relay hint del tag a del premio no es '
            'ws(s) (NIP-58)';
      }
      final awarded = tags('p');
      if (awarded.isEmpty) {
        return 'invalid: premio kind 8 sin tag p de premiado '
            '(NIP-58)';
      }
      final seen = <String>{};
      for (final tag in awarded) {
        if (tag.length < 2 || !_hex64.hasMatch(tag[1])) {
          return 'invalid: premiado p del kind 8 no es pubkey '
              'hex64 (NIP-58)';
        }
        if (!seen.add(tag[1])) {
          return 'invalid: premiado p repetido en premio kind 8 '
              '(NIP-58)';
        }
        if (!_isValidHint(tag)) {
          return 'invalid: relay hint del tag p del premio no '
              'es ws(s) (NIP-58)';
        }
      }
      return null;

    case 10008:
    case 30008:
      // Ordered, consecutive a(30009)+e(award) pairs among the
      // a/e tags; in profile 10008 a lone a(30008) references
      // a whole set. The spec says clients should ignore an
      // orphan a/e: here it is rejected, like every other
      // invalid shape this relay does not store.
      final pairs = [
        for (final t in event.tags)
          if (t.isNotEmpty && (t[0] == 'a' || t[0] == 'e')) t
      ];
      final definitions = <String>{};
      final awards = <String>{};
      var i = 0;
      while (i < pairs.length) {
        final tag = pairs[i];
        if (tag[0] == 'e') {
          return 'invalid: tag e sin su a de definición antes '
              'en insignias kind ${event.kind} (NIP-58)';
        }
        final coordinate = tag.length >= 2 ? _coordinate(tag[1]) : null;
        if (coordinate == null ||
            (coordinate.kind != 30009 &&
                !(event.kind == 10008 && coordinate.kind == 30008))) {
          return 'invalid: tag a de insignias kind '
              '${event.kind} no es coordenada 30009'
              '${event.kind == 10008 ? ' ni 30008' : ''} (NIP-58)';
        }
        if (!_isValidHint(tag)) {
          return 'invalid: relay hint del tag a de insignias '
              'no es ws(s) (NIP-58)';
        }
        if (!definitions.add(tag[1])) {
          return 'invalid: insignia repetida en kind '
              '${event.kind} (NIP-58)';
        }
        if (coordinate.kind == 30008) {
          i++; // whole set referenced, with no e following it
          continue;
        }
        if (i + 1 >= pairs.length || pairs[i + 1][0] != 'e') {
          return 'invalid: tag a de definición sin su e de '
              'premio en insignias kind ${event.kind} (NIP-58)';
        }
        final award = pairs[i + 1];
        if (award.length < 2 || !_hex64.hasMatch(award[1])) {
          return 'invalid: tag e de premio no es id hex64 en '
              'insignias kind ${event.kind} (NIP-58)';
        }
        if (!_isValidHint(award)) {
          return 'invalid: relay hint del tag e de premio no '
              'es ws(s) (NIP-58)';
        }
        if (!awards.add(award[1])) {
          return 'invalid: premio e repetido en insignias kind '
              '${event.kind} (NIP-58)';
        }
        i += 2;
      }
      return null;

    default:
      return null;
  }
}
