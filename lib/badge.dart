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
import 'hex.dart';
import 'relay_url.dart';

/// Whether [value] is empty after `trim`, scanned without
/// copying it. The character set is exactly Dart's `trim`
/// set, swept against `trim().isEmpty` over the whole BMP
/// (.tmp/bench_badge1813.dart).
bool _isBlank(String value) {
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final space = c == 0x20 ||
        (c >= 0x09 && c <= 0x0d) ||
        c == 0x85 ||
        c == 0xa0 ||
        c == 0x1680 ||
        (c >= 0x2000 && c <= 0x200a) ||
        c == 0x2028 ||
        c == 0x2029 ||
        c == 0x202f ||
        c == 0x205f ||
        c == 0x3000 ||
        c == 0xfeff;
    if (!space) return false;
  }
  return true;
}

/// Whether [value] is `widthxheight` with both sides free of
/// a leading zero (the `^[1-9]\d*x[1-9]\d*$` RegExp this
/// replaces), scanned in place.
bool _isDimensions(String value) {
  var i = 0;
  bool side() {
    if (i >= value.length) return false;
    final first = value.codeUnitAt(i);
    if (first < 0x31 || first > 0x39) return false;
    i++;
    while (i < value.length) {
      final c = value.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) break;
      i++;
    }
    return true;
  }

  if (!side()) return false;
  if (i >= value.length || value.codeUnitAt(i) != 0x78) return false;
  i++;
  if (!side()) return false;
  return i == value.length;
}

/// Whether [text] is an http/https URL with a host. The
/// common shape (lowercase scheme, plain host, optional
/// digit port, printable ASCII path) is accepted by
/// scanning, like the shared relay-URL scan; anything
/// outside it falls back to `Uri.tryParse`, so acceptance
/// is unchanged.
bool _isHttpUrl(String text) {
  var i = 0;
  if (text.startsWith('https://')) {
    i = 8;
  } else if (text.startsWith('http://')) {
    i = 7;
  } else {
    return _isHttpUrlSlow(text);
  }
  final start = i;
  var colonPos = -1;
  var portDigits = 0;
  for (; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x2f || c == 0x3f || c == 0x23) break; // / ? #
    if (c == 0x3a) {
      // :
      if (colonPos != -1) return _isHttpUrlSlow(text);
      colonPos = i;
      continue;
    }
    if (colonPos != -1) {
      if (c < 0x30 || c > 0x39) return _isHttpUrlSlow(text);
      if (++portDigits > 5) return _isHttpUrlSlow(text);
      continue;
    }
    final hostChar = (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x2d || // -
        c == 0x2e || // .
        c == 0x5f; // _
    if (!hostChar) return _isHttpUrlSlow(text);
  }
  final hostEnd = colonPos != -1 ? colonPos : i;
  if (hostEnd == start) return _isHttpUrlSlow(text);
  if (colonPos != -1) {
    if (portDigits == 0) return _isHttpUrlSlow(text);
    var port = 0;
    for (var j = colonPos + 1; j < i; j++) {
      port = port * 10 + (text.codeUnitAt(j) - 0x30);
    }
    if (port > 65535) return _isHttpUrlSlow(text);
  }
  for (var j = i; j < text.length; j++) {
    final c = text.codeUnitAt(j);
    if (c < 0x21 || c > 0x7e) return _isHttpUrlSlow(text);
    if (c == 0x25 || // %
        c == 0x5c || // backslash
        c == 0x5e || // ^
        c == 0x60 || // `
        c == 0x7b || // {
        c == 0x7d || // }
        c == 0x7c || // |
        c == 0x3c || // <
        c == 0x3e || // >
        c == 0x22 || // "
        c == 0x5b || // [
        c == 0x5d) {
      // ]
      return _isHttpUrlSlow(text);
    }
  }
  return true;
}

bool _isHttpUrlSlow(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Whether the tag's relay hint (third position), when
/// present and non-empty, is a ws(s) URL.
bool _isValidHint(List<String> tag) {
  if (tag.length < 3 || tag[2].isEmpty) return true;
  return isValidRelayUrl(tag[2]);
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
  if (kind == null || !isLowercaseHex(pubkey, 64) || d.isEmpty) return null;
  return (kind: kind, pubkey: pubkey, d: d);
}

/// The rejection for an `image`/`thumb` tag, or null when
/// its URL is http(s) and its optional dimensions parse.
String? _imageFailure(List<String> tag) {
  if (tag.length < 2 || !_isHttpUrl(tag[1])) {
    return 'invalid: tag ${tag[0]} de insignia no es URL '
        'http(s) (NIP-58)';
  }
  if (tag.length >= 3 && tag[2].isNotEmpty && !_isDimensions(tag[2])) {
    return 'invalid: dimensiones de ${tag[0]} de insignia '
        'deben ser anchoxalto (NIP-58)';
  }
  return null;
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
///
/// The tag list is walked in place instead of building a
/// fresh list per tag name, hex64 ids and dimensions are
/// scanned instead of RegExp-matched, relay hints go
/// through the shared [isValidRelayUrl] scan and image
/// URLs through the analogous http(s) scan above (both
/// fall back to `Uri.tryParse` outside the common shape,
/// so acceptance is unchanged): a full definition measured
/// ~2.42 -> ~0.63 us, an award with one hinted `p`
/// ~4.65 -> ~0.89 us, ten hinted `p` ~20.3 -> ~3.3 us and
/// a profile with five hinted pairs ~19.7 -> ~3.8 us, AOT,
/// alternating rounds (.tmp/bench_badge1813.dart, which
/// also sweeps old against new over 126,231 cases with the
/// same reasons).
String? invalidBadgeReason(Event event) {
  switch (event.kind) {
    case 30009:
      // One walk; the counts and first failures are judged
      // afterwards in the original precedence (d, name,
      // description, image count, then image before thumb
      // whatever the tag order).
      var dCount = 0;
      List<String>? dTag;
      var nameCount = 0;
      List<String>? nameTag;
      var descCount = 0;
      List<String>? descTag;
      var imageCount = 0;
      String? imageFailure;
      String? thumbFailure;
      for (final t in event.tags) {
        if (t.isEmpty) continue;
        switch (t[0]) {
          case 'd':
            dCount++;
            dTag ??= t;
          case 'name':
            nameCount++;
            nameTag ??= t;
          case 'description':
            descCount++;
            descTag ??= t;
          case 'image':
            imageCount++;
            imageFailure ??= _imageFailure(t);
          case 'thumb':
            thumbFailure ??= _imageFailure(t);
        }
      }
      if (dCount != 1 || dTag!.length < 2 || dTag[1].isEmpty) {
        return 'invalid: definición de insignia kind 30009 exige '
            'exactamente un tag d no vacío (NIP-58)';
      }
      if (nameCount > 1) {
        return 'invalid: tag name duplicado en definición '
            'de insignia (NIP-58)';
      }
      if (nameTag != null && (nameTag.length < 2 || _isBlank(nameTag[1]))) {
        return 'invalid: tag name vacío en definición de '
            'insignia (NIP-58)';
      }
      if (descCount > 1) {
        return 'invalid: tag description duplicado en definición '
            'de insignia (NIP-58)';
      }
      if (descTag != null && (descTag.length < 2 || _isBlank(descTag[1]))) {
        return 'invalid: tag description vacío en definición de '
            'insignia (NIP-58)';
      }
      if (imageCount > 1) {
        return 'invalid: tag image duplicado en definición de '
            'insignia (NIP-58)';
      }
      return imageFailure ?? thumbFailure;

    case 8:
      var aCount = 0;
      List<String>? aTag;
      for (final t in event.tags) {
        if (t.isNotEmpty && t[0] == 'a') {
          aCount++;
          aTag ??= t;
        }
      }
      if (aCount != 1 || aTag!.length < 2) {
        return 'invalid: premio kind 8 exige exactamente un tag '
            'a a la definición (NIP-58)';
      }
      final coordinate = _coordinate(aTag[1]);
      if (coordinate == null || coordinate.kind != 30009) {
        return 'invalid: tag a del premio no es coordenada '
            '30009:emisor:d (NIP-58)';
      }
      if (coordinate.pubkey != event.pubkey) {
        return 'invalid: el premio kind 8 solo lo firma el '
            'emisor de la definición (NIP-58)';
      }
      if (!_isValidHint(aTag)) {
        return 'invalid: relay hint del tag a del premio no es '
            'ws(s) (NIP-58)';
      }
      final seen = <String>{};
      var anyP = false;
      for (final tag in event.tags) {
        if (tag.isEmpty || tag[0] != 'p') continue;
        anyP = true;
        if (tag.length < 2 || !isLowercaseHex(tag[1], 64)) {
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
      if (!anyP) {
        return 'invalid: premio kind 8 sin tag p de premiado '
            '(NIP-58)';
      }
      return null;

    case 10008:
    case 30008:
      // Ordered, consecutive a(30009)+e(award) pairs among the
      // a/e tags; in profile 10008 a lone a(30008) references
      // a whole set. The spec says clients should ignore an
      // orphan a/e: here it is rejected, like every other
      // invalid shape this relay does not store. Walked with
      // a pending-award flag instead of building the pairs
      // list first.
      final definitions = <String>{};
      final awards = <String>{};
      var pendingAward = false;
      for (final tag in event.tags) {
        if (tag.isEmpty || (tag[0] != 'a' && tag[0] != 'e')) continue;
        if (pendingAward) {
          if (tag[0] != 'e') {
            return 'invalid: tag a de definición sin su e de '
                'premio en insignias kind ${event.kind} (NIP-58)';
          }
          pendingAward = false;
          if (tag.length < 2 || !isLowercaseHex(tag[1], 64)) {
            return 'invalid: tag e de premio no es id hex64 en '
                'insignias kind ${event.kind} (NIP-58)';
          }
          if (!_isValidHint(tag)) {
            return 'invalid: relay hint del tag e de premio no '
                'es ws(s) (NIP-58)';
          }
          if (!awards.add(tag[1])) {
            return 'invalid: premio e repetido en insignias kind '
                '${event.kind} (NIP-58)';
          }
          continue;
        }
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
        if (coordinate.kind != 30008) pendingAward = true;
      }
      if (pendingAward) {
        return 'invalid: tag a de definición sin su e de '
            'premio en insignias kind ${event.kind} (NIP-58)';
      }
      return null;

    default:
      return null;
  }
}
