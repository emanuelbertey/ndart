/// NIP-87 ecash mint discovery, relay side: kind 38172
/// (Cashu announcement), 38173 (Fedimint announcement) and
/// 38000 (a user's recommendation), all three addressable
/// (replacement by author+kind+`d` and `#d`/`#k`/`#u`/`#a`
/// filters are already handled by NIP-01/SQLite; here only
/// the shape is validated, so a broken announcement is
/// neither stored nor overwrites the valid one). The relay
/// does not connect to the mint nor check that it exists or
/// is honest: discovering and trusting is the client's job
/// (the spec itself warns against querying announcements
/// without a web of trust); here only well-formed events
/// get in.
///
/// Announcement (38172/38173): exactly one whitespace-free
/// `d` (the spec says it SHOULD be the Cashu mint pubkey /
/// the federation id, without fixing a format, so hex is
/// not required), at least one non-repeated `u` connection
/// tag — an http(s) URL for Cashu, a `fed11…` invite code
/// for Fedimint, with an optional `cashu`/`fedimint` marker
/// matching the kind —, `nuts` (Cashu only) or `modules`
/// (Fedimint only) at most once, a comma-separated list
/// without repeats, and `n` at most once with the spec's
/// network (mainnet/testnet/signet/regtest). `content` is
/// empty or kind-0-like metadata: a JSON object.
///
/// Recommendation (38000): one `d` (the recommended mint's
/// identifier) and one `k` with the recommended kind
/// (`38172`/`38173`), as the main part of the spec defines;
/// the spec's final example, recommending two mints in one
/// event without `d`/`k`, contradicts that definition and
/// addressable replacement, so it is not accepted. Optional
/// `u` connection tags (several, non-repeated, optional
/// marker matching `k` and shape by type: http(s) URL for
/// Cashu, `fed11…` for Fedimint) and optional `a` tags to
/// the announcement coordinate (kind, pubkey and `d` joined
/// by colons, same `k` and same `d` as the recommendation,
/// optional ws(s) hint and marker). `content` is the free
/// review and may be empty.
///
/// Unknown tags pass through (`alt`, `t`, … are validated
/// by their own NIPs): each client adds its own without the
/// relay understanding them. `nuts` in a Fedimint
/// announcement or `modules` in a Cashu one is rejected: it
/// is the other type's announcement copied by mistake.
library;

import 'event.dart';
import 'limits.dart';

/// Kind 38000: a user's recommendation of an ecash mint.
const kindMintRecommendation = 38000;

/// Kind 38172: a Cashu mint announcement.
const kindMintCashu = 38172;

/// Kind 38173: a Fedimint federation announcement.
const kindMintFedimint = 38173;

final _noWhitespace = RegExp(r'^\S+$');
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _fedimintInvite = RegExp(r'^fed11[a-z0-9]+$');
final _positiveInteger = RegExp(r'^[1-9]\d*$');
final _module = RegExp(r'^[a-z0-9][a-z0-9_-]*$');

const _networks = {'mainnet', 'testnet', 'signet', 'regtest'};

String _invalid(String detail) => 'invalid: $detail (NIP-87)';

bool _urlHttp(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      _noWhitespace.hasMatch(value);
}

bool _urlWs(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      _noWhitespace.hasMatch(value);
}

/// Expected marker for the recommended/announced mint kind.
String _marker(int kindMint) =>
    kindMint == kindMintCashu ? 'cashu' : 'fedimint';

/// Shape of a `u` connection tag by mint type; null when it
/// is fine. The optional third element is the marker.
String? _connectionReason(List<String> tag, int kindMint) {
  if (tag.length < 2 || tag.length > 3) {
    return _invalid('tag u debe ser ["u", <conexión>, <marca>?]');
  }
  if (tag.length == 3 && tag[2] != _marker(kindMint)) {
    return _invalid(
      'marca "${tag[2]}" del tag u no es "${_marker(kindMint)}" '
      'para kind $kindMint',
    );
  }
  if (kindMint == kindMintCashu && !_urlHttp(tag[1])) {
    return _invalid('tag u de mint Cashu debe ser URL http(s) del mint');
  }
  if (kindMint == kindMintFedimint && !_fedimintInvite.hasMatch(tag[1])) {
    return _invalid('tag u de Fedimint debe ser código de invitación fed11…');
  }
  return null;
}

/// Comma-separated list (`nuts`/`modules`): each item in
/// shape and without repeats; null when it is fine.
String? _csvListReason(String name, String value, RegExp shape) {
  final items = value.split(',');
  final seen = <String>{};
  for (final item in items) {
    if (!shape.hasMatch(item)) {
      return _invalid(
        'tag $name debe ser lista separada por comas sin espacios',
      );
    }
    if (!seen.add(item)) {
      return _invalid('tag $name repite "$item"');
    }
  }
  return null;
}

/// Returns null when [event] is not a NIP-87 kind or is
/// well formed; otherwise the rejection reason. Checks the
/// single whitespace-free `d`, the `u` connection tags and
/// their markers, `nuts`/`modules` and `n` on announcements
/// (38172/38173), and `k`, `u` and `a` on recommendations
/// (38000), as described in the library documentation.
String? invalidMintEcashReason(Event event) {
  if (event.kind != kindMintRecommendation &&
      event.kind != kindMintCashu &&
      event.kind != kindMintFedimint) {
    return null;
  }
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];

  // The d is the addressable identity: without it (or with two) the
  // announcement/recommendation cannot be replaced or queried.
  final ds = tags('d');
  if (ds.length != 1 ||
      ds.single.length != 2 ||
      !_noWhitespace.hasMatch(ds.single[1])) {
    return _invalid(
      'kind ${event.kind} exige exactamente un tag d sin espacios',
    );
  }
  final d = ds.single[1];

  if (event.kind == kindMintRecommendation) {
    final ks = tags('k');
    if (ks.length != 1 ||
        ks.single.length != 2 ||
        (ks.single[1] != '$kindMintCashu' &&
            ks.single[1] != '$kindMintFedimint')) {
      return _invalid('recomendación 38000 exige un tag k "38172" o "38173"');
    }
    final kindMint = int.parse(ks.single[1]);

    final connections = <String>{};
    for (final tag in tags('u')) {
      final reason = _connectionReason(tag, kindMint);
      if (reason != null) return reason;
      if (!connections.add(tag[1])) {
        return _invalid('tag u repetido en recomendación: ${tag[1]}');
      }
    }
    final coordinates = <String>{};
    for (final tag in tags('a')) {
      if (tag.length < 2 || tag.length > 4) {
        return _invalid(
          'tag a debe ser ["a", "<kind>:<pubkey>:<d>", <hint>?, <marca>?]',
        );
      }
      final parts = tag[1].split(':');
      if (parts.length < 3 ||
          parts[0] != '$kindMint' ||
          !_hex64.hasMatch(parts[1]) ||
          parts.sublist(2).join(':') != d) {
        return _invalid(
          'tag a de recomendación debe apuntar a $kindMint:<pubkey>:$d',
        );
      }
      if (tag.length >= 3 && tag[2].isNotEmpty && !_urlWs(tag[2])) {
        return _invalid('hint del tag a debe ser URL ws(s) del relay');
      }
      if (tag.length == 4 && tag[3] != _marker(kindMint)) {
        return _invalid(
          'marca "${tag[3]}" del tag a no es "${_marker(kindMint)}" '
          'para kind $kindMint',
        );
      }
      if (!coordinates.add(tag[1])) {
        return _invalid('tag a repetido en recomendación: ${tag[1]}');
      }
    }
    return null;
  }

  // Cashu/Fedimint announcement.
  final kindMint = event.kind;
  final connections = tags('u');
  if (connections.isEmpty) {
    return _invalid(
      'anuncio kind $kindMint sin tag u: no dice cómo conectarse',
    );
  }
  final seen = <String>{};
  for (final tag in connections) {
    final reason = _connectionReason(tag, kindMint);
    if (reason != null) return reason;
    if (!seen.add(tag[1])) {
      return _invalid('tag u repetido en anuncio: ${tag[1]}');
    }
  }

  final own = kindMint == kindMintCashu ? 'nuts' : 'modules';
  final other = kindMint == kindMintCashu ? 'modules' : 'nuts';
  if (tags(other).isNotEmpty) {
    return _invalid(
      'tag $other es del otro tipo de mint, no de kind $kindMint',
    );
  }
  final lists = tags(own);
  if (lists.length > 1) {
    return _invalid('tag $own duplicado en anuncio kind $kindMint');
  }
  if (lists.isNotEmpty) {
    final tag = lists.single;
    if (tag.length != 2) {
      return _invalid('tag $own debe ser ["$own", "<lista>"]');
    }
    final reason = _csvListReason(
      own,
      tag[1],
      kindMint == kindMintCashu ? _positiveInteger : _module,
    );
    if (reason != null) return reason;
  }

  final networks = tags('n');
  if (networks.length > 1) {
    return _invalid('tag n duplicado en anuncio kind $kindMint');
  }
  if (networks.isNotEmpty &&
      (networks.single.length != 2 ||
          !_networks.contains(networks.single[1]))) {
    return _invalid('tag n debe ser mainnet, testnet, signet o regtest');
  }

  if (event.content.isNotEmpty) {
    dynamic metadata;
    try {
      metadata = boundedJsonDecode(event.content);
    } catch (_) {
      metadata = null;
    }
    if (metadata is! Map) {
      return _invalid(
        'content de anuncio kind $kindMint debe ir vacío o ser '
        'metadata JSON tipo kind 0',
      );
    }
  }
  return null;
}
