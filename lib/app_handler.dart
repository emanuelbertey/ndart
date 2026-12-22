/// NIP-89 recommended application handlers, relay side:
/// discovering which app opens an unknown kind. An app
/// publishes its handler card, kind 31990 (addressable,
/// `d` = random id, one `k` tag per kind it handles,
/// per-platform URL templates with the `<bech32>`
/// placeholder the client replaces with the NIP-19 entity,
/// and optional kind-0-like metadata in `content`; empty
/// means use the author's kind 0). A user recommends apps
/// with kind 31989 (addressable, `d` = the recommended
/// kind, one `a` tag per 31990 card with optional relay
/// hint and platform). The client flow is REQ 31989
/// `#d`=[kind] from its web of trust, then fetch the 31990
/// card by coordinate, or directly REQ 31990 `#k`=[kind].
/// Only the shape is validated here; which app is
/// trustworthy is decided by the client with its network,
/// not by the relay.
///
/// The `client` tag is also validated wherever it appears:
/// `["client", &lt;name>, &lt;optional 31990 coordinate>,
/// &lt;optional ws(s) relay hint>]`, at most one per event.
///
/// Decisions where the spec says SHOULD or stays silent:
/// the relay hint and platform of the 31989 `a` tag are
/// optional (with 3 elements the third may be a hint or a
/// platform, and an empty hint works as a placeholder when
/// a platform follows); a recommendation without `a` tags
/// is accepted, because being addressable it replaces the
/// previous one and so withdraws a recommendation; in
/// 31990 no known platform tag is required (web/ios/
/// android are validated, a future platform passes as an
/// unknown tag) nor must the template carry `<bech32>`
/// (the MUST to replace it is the client's); `latest`/
/// `next` point to kind 35128 site manifests with an
/// optional ws(s) hint, at most one of each, and the
/// pubkey may differ from the card's.
library;

import 'event.dart';
import 'dns_identifier.dart';
import 'limits.dart';

/// Kind 31989: a user's recommendation of apps for the
/// kind named in the `d` tag.
const kindAppRecommendation = 31989;

/// Kind 31990: an app's handler card, declaring the kinds
/// it handles with `k` tags.
const kindAppCard = 31990;

/// Kind 35128: site manifest a 31990 card may point to
/// with its `latest`/`next` tags.
const kindSiteManifest = 35128;

final _canonicalKind = RegExp(r'^(0|[1-9]\d*)$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _platform = RegExp(r'^[a-z0-9][a-z0-9_-]*$');
final _entity = RegExp(r'^[a-z][a-z0-9]*$');

const _knownPlatforms = {'web', 'ios', 'android'};

String _invalid(String detail) => 'invalid: $detail (NIP-89)';

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

/// Kind as a `d`/`k` tag value: canonical decimal (no
/// leading zeros, so the `#d`/`#k` filter matches the
/// exact string the client asks for) in the NIP-01 range.
bool _isKind(String value) {
  if (!_canonicalKind.hasMatch(value)) return false;
  final kind = int.tryParse(value);
  return kind != null && kind <= 65535;
}

/// Parsed `kind:pubkey:d` coordinate, or null if it does
/// not have that shape. The `d` may contain `:` inside.
({int kind, String pubkey, String d})? _parseCoordinate(String value) {
  final m = _coordinate.firstMatch(value);
  if (m == null) return null;
  final kind = int.tryParse(m.group(1)!);
  if (kind == null || kind > 65535) return null;
  return (kind: kind, pubkey: m.group(2)!, d: m.group(3)!);
}

bool _isValidUrl(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

bool _isHint(String value) => _isValidUrl(value, {'ws', 'wss'});

/// `client` tag in any kind: null if it is fine.
String? _clientReason(Event event) {
  final clients = _tags(event, 'client');
  if (clients.length > 1) {
    return _invalid('tag client duplicado, a lo sumo uno por evento');
  }
  if (clients.isEmpty) return null;
  final tag = clients.single;
  if (tag.length < 2 || tag.length > 4 || tag[1].trim().isEmpty) {
    return _invalid(
      'tag client debe ser ["client", <nombre>, '
      '<coordenada 31990 opcional>, <relay hint ws(s) opcional>]',
    );
  }
  if (tag.length >= 3) {
    final coord = _parseCoordinate(tag[2]);
    if (coord == null || coord.kind != kindAppCard || coord.d.isEmpty) {
      return _invalid(
        'tag client con dirección que no es '
        'coordenada de ficha 31990:pubkey:d',
      );
    }
  }
  if (tag.length == 4 && !_isHint(tag[3])) {
    return _invalid('tag client con relay hint que no es ws(s)');
  }
  return null;
}

/// A single 2-element `d` tag; returns its value or the
/// rejection reason in [error].
({String? value, String? error}) _singleD(Event event, String what) {
  final ds = _tags(event, 'd');
  if (ds.length != 1 || ds.single.length != 2) {
    return (
      value: null,
      error: _invalid('$what exige un solo tag d con su valor'),
    );
  }
  return (value: ds.single[1], error: null);
}

/// Kind 31989: recommendation of apps for the `d` kind.
String? _recommendationReason(Event event) {
  final d = _singleD(event, 'recomendación 31989');
  if (d.error != null) return d.error;
  if (!_isKind(d.value!)) {
    return _invalid(
      'tag d de 31989 debe ser el kind '
      'recomendado, decimal canónico 0-65535',
    );
  }
  final seen = <String>{};
  for (final tag in _tags(event, 'a')) {
    if (tag.length < 2 || tag.length > 4) {
      return _invalid(
        'tag a de 31989 debe ser ["a", '
        '"31990:pubkey:d", <relay hint opcional>, '
        '<plataforma opcional>]',
      );
    }
    final coord = _parseCoordinate(tag[1]);
    if (coord == null || coord.kind != kindAppCard || coord.d.isEmpty) {
      return _invalid(
        'tag a de 31989 debe apuntar a una '
        'ficha 31990:pubkey:d',
      );
    }
    // Third element: relay hint, platform, or empty
    // placeholder if the platform comes in the fourth.
    String? platform;
    if (tag.length >= 3 && tag[2].isNotEmpty) {
      if (_isHint(tag[2])) {
        // valid hint, the platform may come afterwards
      } else if (tag.length == 3 && _platform.hasMatch(tag[2])) {
        platform = tag[2];
      } else {
        return _invalid(
          'tag a de 31989 con tercer elemento que '
          'no es relay hint ws(s) ni plataforma',
        );
      }
    }
    if (tag.length == 4) {
      if (!_platform.hasMatch(tag[3])) {
        return _invalid(
          'tag a de 31989 con plataforma inválida '
          '(minúsculas, sin espacios)',
        );
      }
      platform = tag[3];
    }
    if (!seen.add('${tag[1]}|${platform ?? ''}')) {
      return _invalid(
        'tag a repetido en 31989 para la misma '
        'ficha y plataforma',
      );
    }
  }
  return null;
}

/// 31990 `content`: empty or kind-0-like metadata.
String? _cardContentReason(Event event) {
  if (event.content.isEmpty) return null;
  Object? data;
  try {
    data = boundedJsonDecode(event.content);
  } catch (_) {
    return _invalid(
      'content de 31990 debe ser vacío o un '
      'objeto JSON tipo metadata kind 0',
    );
  }
  if (data is! Map<String, dynamic>) {
    return _invalid(
      'content de 31990 debe ser vacío o un '
      'objeto JSON tipo metadata kind 0',
    );
  }
  const textFields = {
    'name',
    'display_name',
    'about',
    'picture',
    'website',
    'banner',
    'nip05',
    'lud16',
    'lud06',
  };
  const urlFields = {'picture', 'website', 'banner'};
  for (final field in textFields) {
    final value = data[field];
    if (value == null) continue;
    if (value is! String) {
      return _invalid(
        'campo $field de la ficha 31990 debe '
        'ser string',
      );
    }
    if (urlFields.contains(field) &&
        value.isNotEmpty &&
        !_isValidUrl(value, {'http', 'https'})) {
      return _invalid(
        'campo $field de la ficha 31990 no es '
        'URL http(s)',
      );
    }
    // The content is kind-0-like metadata: nip05 with the
    // same NIP-05 shape as in the profile (empty = no
    // identifier).
    if (field == 'nip05' &&
        value.isNotEmpty &&
        !isValidNip05Identifier(value)) {
      return 'invalid: campo nip05 de la ficha 31990 no es un '
          'identificador DNS <local-part>@<domain> válido '
          '(NIP-05)';
    }
  }
  final bot = data['bot'];
  if (bot != null && bot is! bool) {
    return _invalid('campo bot de la ficha 31990 debe ser booleano');
  }
  return null;
}

/// Platform URL template: no spaces; `web` requires
/// http(s) with a host, `ios`/`android` an absolute URI
/// (own scheme or https). The `<bech32>` placeholder is
/// substituted before parsing so it does not break the URI.
bool _isValidTemplate(String platform, String value) {
  if (value.isEmpty || value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value.replaceAll('<bech32>', 'bech32'));
  if (uri == null || uri.scheme.isEmpty) return false;
  if (platform == 'web') {
    return (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }
  return true;
}

/// Kind 31990: card of the app that handles kinds.
String? _cardReason(Event event) {
  final d = _singleD(event, 'ficha 31990');
  if (d.error != null) return d.error;
  if (d.value!.isEmpty) {
    return _invalid(
      'tag d de 31990 no puede ser vacío, es el '
      'id de la ficha',
    );
  }

  final ks = _tags(event, 'k');
  if (ks.isEmpty) {
    return _invalid(
      'ficha 31990 sin tag k: no declara qué '
      'kind maneja',
    );
  }
  final seenKinds = <String>{};
  for (final tag in ks) {
    if (tag.length != 2 || !_isKind(tag[1])) {
      return _invalid(
        'tag k de 31990 debe ser ["k", <kind>] '
        'decimal canónico 0-65535',
      );
    }
    if (!seenKinds.add(tag[1])) {
      return _invalid('tag k repetido en 31990 para el mismo kind');
    }
  }

  // latest/next: 35128 site manifest, one of each.
  for (final name in ['latest', 'next']) {
    final tags = _tags(event, name);
    if (tags.length > 1) {
      return _invalid('tag $name duplicado en 31990');
    }
    if (tags.isEmpty) continue;
    final tag = tags.single;
    final coord = tag.length >= 2 ? _parseCoordinate(tag[1]) : null;
    if (tag.length < 2 ||
        tag.length > 3 ||
        coord == null ||
        coord.kind != kindSiteManifest ||
        coord.d.isEmpty ||
        (tag.length == 3 && !_isHint(tag[2]))) {
      return _invalid(
        'tag $name de 31990 debe ser '
        '["$name", "35128:pubkey:d", <relay hint ws(s) '
        'opcional>]',
      );
    }
  }

  // Templates per known platform, at most one per
  // platform+entity (no entity = generic).
  final templates = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty || !_knownPlatforms.contains(tag[0])) continue;
    final platform = tag[0];
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_isValidTemplate(platform, tag[1]) ||
        (tag.length == 3 && !_entity.hasMatch(tag[2]))) {
      return _invalid(
        'tag $platform de 31990 debe ser '
        '["$platform", <plantilla de URL con <bech32>>, '
        '<entidad NIP-19 opcional>]',
      );
    }
    final entity = tag.length == 3 ? tag[2] : '';
    if (!templates.add('$platform|$entity')) {
      return _invalid(
        'tag $platform repetido en 31990 para '
        'la misma entidad',
      );
    }
  }

  return _cardContentReason(event);
}

/// Returns null when [event] is neither 31989/31990 nor
/// carries a `client` tag, or when it is well formed;
/// otherwise the rejection reason.
String? invalidAppHandlerReason(Event event) {
  if (event.kind != kindAppRecommendation &&
      event.kind != kindAppCard &&
      !event.hasTag('client')) {
    return null;
  }
  final clientReason = _clientReason(event);
  if (clientReason != null) return clientReason;
  if (event.kind == kindAppRecommendation) {
    return _recommendationReason(event);
  }
  if (event.kind == kindAppCard) return _cardReason(event);
  return null;
}
