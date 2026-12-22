/// NIP-39 external identities, relay side: replaceable kind
/// 10011 (one list per author; replacement is already handled
/// by NIP-01/SQLite) with `i` tags of the form
/// `["i", "<platform>:<identity>", "<proof>", ...]`. The proof
/// points to a post/gist/message on the other platform holding
/// the verification text and the author's npub; checking it is
/// the client's job (the relay never fetches it), here only the
/// shape is validated so a broken claim is neither stored nor
/// overwrites the previous valid list.
///
/// Spec platforms and their identity/proof shapes: `github`
/// user + hex gist id, `twitter` user + numeric tweet id,
/// `mastodon` `instance/@user` (optional port) + numeric post
/// id, `telegram` numeric user id + `<channel>/<message>`,
/// `bluesky` domain-like handle + record key, `discord` user +
/// numeric `<guild>/<channel>/<message>`. An unknown platform
/// passes with a generic shape (name `a-z0-9._-/` without `:`,
/// identity and proof without spaces): the spec leaves the
/// door open to new claim types. Extra values in the `i` tag
/// are accepted (future extensibility). No `i` tags is valid:
/// that is how claims are withdrawn. `content` must be empty,
/// claims live in tags.
///
/// The `i` tag in other kinds is NIP-73 (external content ids)
/// and is not touched here.
library;

import 'event.dart';

/// NIP-39 external identity claims list kind (replaceable).
const kindExternalIdentities = 10011;

final _platform = RegExp(r'^[a-z0-9._/-]+$');
final _noSpaces = RegExp(r'^\S+$');
final _digits = RegExp(r'^\d+$');
final _hex = RegExp(r'^[0-9a-fA-F]+$');
// GitHub user: alphanumeric and single hyphens, not starting
// or ending with a hyphen, up to 39 characters.
final _githubUser = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$',
);
final _twitterUser = RegExp(r'^[A-Za-z0-9_]{1,15}$');
// Mastodon instance[:port]/@user.
final _mastodonIdentity = RegExp(
  r'^([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+)(?::(\d{1,5}))?/@([A-Za-z0-9_][A-Za-z0-9_.-]*)$',
);
// Bluesky handle: a domain with at least one dot.
final _blueskyHandle = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$',
);
final _recordKey = RegExp(r'^[A-Za-z0-9._~-]+$');
final _telegramChannel = RegExp(r'^[A-Za-z0-9_]{5,32}$');
// Current Discord user (lowercase, digits, _ and .) or the old
// name#4-digit-discriminator form.
final _discordUser = RegExp(r'^(?:[a-z0-9_.]{2,32}|[^\s#]{2,32}#\d{4})$');

String _invalid(String detail) => 'invalid: $detail (NIP-39)';

/// Identity/proof shape per platform; null when it is fine.
String? _claimReason(String platform, String identity, String proof) {
  switch (platform) {
    case 'github':
      if (!_githubUser.hasMatch(identity)) {
        return _invalid('identidad github no es un usuario válido');
      }
      if (!_hex.hasMatch(proof) || proof.length > 64) {
        return _invalid('prueba github debe ser el id hex de un gist');
      }
    case 'twitter':
      if (!_twitterUser.hasMatch(identity)) {
        return _invalid('identidad twitter no es un usuario válido');
      }
      if (!_digits.hasMatch(proof)) {
        return _invalid('prueba twitter debe ser el id numérico de un tweet');
      }
    case 'mastodon':
      final m = _mastodonIdentity.firstMatch(identity);
      final port = m?.group(2) == null ? null : int.parse(m!.group(2)!);
      if (m == null || (port != null && (port < 1 || port > 65535))) {
        return _invalid('identidad mastodon debe ser instancia/@usuario');
      }
      if (!_digits.hasMatch(proof)) {
        return _invalid('prueba mastodon debe ser el id numérico de un post');
      }
    case 'telegram':
      if (!_digits.hasMatch(identity)) {
        return _invalid(
          'identidad telegram debe ser el id numérico '
          'de usuario',
        );
      }
      final parts = proof.split('/');
      if (parts.length != 2 ||
          !_telegramChannel.hasMatch(parts[0]) ||
          !_digits.hasMatch(parts[1])) {
        return _invalid('prueba telegram debe ser <canal>/<id de mensaje>');
      }
    case 'bluesky':
      if (!_blueskyHandle.hasMatch(identity)) {
        return _invalid(
          'identidad bluesky debe ser un handle tipo '
          'dominio, sin @',
        );
      }
      if (!_recordKey.hasMatch(proof)) {
        return _invalid('prueba bluesky debe ser la record key de un post');
      }
    case 'discord':
      if (!_discordUser.hasMatch(identity)) {
        return _invalid('identidad discord no es un usuario válido');
      }
      final parts = proof.split('/');
      if (parts.length != 3 || parts.any((p) => !_digits.hasMatch(p))) {
        return _invalid(
          'prueba discord debe ser '
          '<guild>/<canal>/<mensaje> numéricos',
        );
      }
    default:
      if (!_noSpaces.hasMatch(identity) || !_noSpaces.hasMatch(proof)) {
        return _invalid('identidad y prueba de $platform sin espacios');
      }
  }
  return null;
}

/// Null when it is not kind 10011 or when it is well formed;
/// otherwise the rejection reason. `content` must be empty and
/// every `i` tag must be `"<platform>:<identity>"` plus a proof
/// shaped for that platform; the same claim twice (even with a
/// different proof or identity case) is invalid, while two
/// different identities on the same platform are fine.
String? invalidExternalIdentitiesReason(Event event) {
  if (event.kind != kindExternalIdentities) return null;
  if (event.content.isNotEmpty) {
    return _invalid(
      'content de kind 10011 debe ir vacío, '
      'los reclamos van en tags i',
    );
  }
  final seen = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty || tag[0] != 'i') continue;
    if (tag.length < 3) {
      return _invalid(
        'tag i exige ["i", "<plataforma>:<identidad>", '
        '"<prueba>"]',
      );
    }
    final cut = tag[1].indexOf(':');
    if (cut <= 0 || cut == tag[1].length - 1) {
      return _invalid('tag i debe ser <plataforma>:<identidad>');
    }
    final platform = tag[1].substring(0, cut);
    final identity = tag[1].substring(cut + 1);
    if (!_platform.hasMatch(platform)) {
      return _invalid(
        'plataforma "$platform" solo admite '
        'a-z, 0-9 y . _ - /',
      );
    }
    final reason = _claimReason(platform, identity, tag[2]);
    if (reason != null) return reason;
    // The same claim twice (even with a different proof or
    // identity case) is invalid shape; two different
    // identities on the same platform are fine.
    if (!seen.add('$platform:${identity.toLowerCase()}')) {
      return _invalid('reclamo $platform:$identity repetido');
    }
  }
  return null;
}
