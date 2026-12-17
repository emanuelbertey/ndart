/// NIP-72, relay side: moderated communities (Reddit
/// style). The definition is the addressable kind 34550
/// (`d` identity, `name`/`description`/`image`/`rules`,
/// moderators in `p` tags marked `moderator`, preferred
/// relays in `relay` tags with an optional
/// `author`/`requests`/`approvals` mark) and a post
/// approval is kind 4550. The post itself today is a
/// NIP-22 comment kind 1111 with root `A`/`K=34550`
/// (already validated by `comment.dart`); a kind 1
/// with an `a` tag to the community is old compatibility
/// and comes in as a plain note.
///
/// An approval MUST carry one or more community `a` tags
/// (`34550:<pubkey>:<d>`), an `e` or a non-community `a`
/// pointing at the post, and the `p` of its author; it
/// SHOULD carry the post embedded in `content` and a `k`
/// with its kind. With an `e` tag the embedded post is a
/// MUST (the relay deletes old versions of a replaceable
/// event and the client must be able to see the approved
/// version), so here it is required and everything is
/// cross-checked: the embedded event verifies its
/// signature (as in a NIP-18 repost), its id is the one
/// in `e`, its author the one in `p`, its kind the one
/// in `k` and, if there is a post `a`, its coordinate is
/// that one. Without `e` (only `a`: the moderator
/// authorizes future changes without re-approving) the
/// `content` may be empty; if present, it is cross-checked
/// the same way.
///
/// Anyone may approve: the spec says the client decides
/// which approvals it honors (SHOULD at least those from
/// the defined moderators), so the relay does NOT filter
/// by moderator — keeping only approvals from the current
/// list would break moderator rotation and the re-signed
/// copies the spec itself recommends. An approval also
/// cannot embed a protected event (`-` tag, NIP-70): that
/// would be republishing it by contraband, just as in a
/// repost. The definition is stored with replacement by
/// author+`d` (SQLite) and everything is filtered by
/// `#a`/`#e`/`#p`/`#k`/`#d`. Unknown tags pass through.
library;

import 'event.dart';
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _numericKind = RegExp(r'^(0|[1-9][0-9]*)$');
final _dimensions = RegExp(r'^[1-9][0-9]*x[1-9][0-9]*$');
final _control = RegExp(r'[\x00-\x1f\x7f]');

List<List<String>> _tags(Event event, String name) => [
      for (final t in event.tags)
        if (t.isNotEmpty && t[0] == name) t
    ];

bool _urlWithHost(String value, Set<String> schemes) {
  if (_control.hasMatch(value) || value.contains(' ')) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      schemes.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Relay hint at position 2 of an `a`/`e`/`p` tag:
/// absent or empty is fine; if present, a ws(s) URL.
bool _isValidHint(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || _urlWithHost(tag[2], {'ws', 'wss'});

/// A `kind:pubkey:d` coordinate already split; the `d`
/// may contain `:` inside. Null if not in that shape.
({int kind, String pubkey, String d})? _coordinate(String value) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0) return null;
  final kindText = value.substring(0, i1);
  if (!_numericKind.hasMatch(kindText)) return null;
  final kind = int.parse(kindText);
  final pubkey = value.substring(i1 + 1, i2);
  if (kind > 65535 || !_hex64.hasMatch(pubkey)) return null;
  return (kind: kind, pubkey: pubkey, d: value.substring(i2 + 1));
}

String? _invalidDefinition(Event event) {
  final ds = _tags(event, 'd');
  if (ds.length != 1 ||
      ds.single.length != 2 ||
      ds.single[1].isEmpty ||
      _control.hasMatch(ds.single[1])) {
    return 'invalid: comunidad kind 34550 debe tener un solo '
        'tag d no vacío (NIP-72)';
  }
  for (final name in ['name', 'description', 'rules']) {
    final tags = _tags(event, name);
    if (tags.length > 1 ||
        (tags.isNotEmpty &&
            (tags.single.length != 2 || tags.single[1].isEmpty))) {
      return 'invalid: tag $name de comunidad debe ser único '
          'y no vacío (NIP-72)';
    }
  }
  final images = _tags(event, 'image');
  if (images.length > 1) {
    return 'invalid: comunidad con más de un tag image (NIP-72)';
  }
  if (images.isNotEmpty) {
    final image = images.single;
    if (image.length < 2 ||
        image.length > 3 ||
        !_urlWithHost(image[1], {'http', 'https'}) ||
        (image.length == 3 &&
            image[2].isNotEmpty &&
            !_dimensions.hasMatch(image[2]))) {
      return 'invalid: tag image de comunidad debe ser '
          '["image", <url http(s)>, <ancho>x<alto> opcional] '
          '(NIP-72)';
    }
  }
  // Moderators: unique hex64 p, ws(s) hint and the
  // moderator mark when a fourth position is present.
  final moderators = <String>{};
  for (final p in _tags(event, 'p')) {
    if (p.length < 2 ||
        p.length > 4 ||
        !_hex64.hasMatch(p[1]) ||
        !_isValidHint(p) ||
        (p.length == 4 && p[3].isNotEmpty && p[3] != 'moderator')) {
      return 'invalid: moderador de comunidad debe ser '
          '["p", <pubkey hex64>, <relay opcional>, "moderator"] '
          '(NIP-72)';
    }
    if (!moderators.add(p[1])) {
      return 'invalid: moderador de comunidad repetido (NIP-72)';
    }
  }
  final relays = <String>{};
  for (final relay in _tags(event, 'relay')) {
    if (relay.length < 2 ||
        relay.length > 3 ||
        !_urlWithHost(relay[1], {'ws', 'wss'}) ||
        (relay.length == 3 &&
            relay[2].isNotEmpty &&
            !{'author', 'requests', 'approvals'}.contains(relay[2]))) {
      return 'invalid: tag relay de comunidad debe ser '
          '["relay", <url ws(s)>, author|requests|approvals '
          'opcional] (NIP-72)';
    }
    final mark = relay.length == 3 ? relay[2] : '';
    if (!relays.add('${relay[1]}|$mark')) {
      return 'invalid: tag relay de comunidad repetido (NIP-72)';
    }
  }
  return null;
}

String? _invalidApproval(Event event) {
  // `a` tags: community ones start with 34550:, the rest
  // points at the approved post (at most one).
  final communities = <String>{};
  ({int kind, String pubkey, String d})? postA;
  for (final a in _tags(event, 'a')) {
    if (a.length < 2 || !_isValidHint(a)) {
      return 'invalid: tag a de aprobación sin coordenada o '
          'con relay hint que no es ws(s) (NIP-72)';
    }
    final coord = _coordinate(a[1]);
    if (coord == null) {
      return 'invalid: tag a de aprobación no es coordenada '
          'kind:pubkey:d (NIP-72)';
    }
    if (coord.kind == 34550) {
      if (coord.d.isEmpty || _control.hasMatch(coord.d)) {
        return 'invalid: tag a de comunidad sin d en la '
            'coordenada 34550 (NIP-72)';
      }
      if (!communities.add(a[1])) {
        return 'invalid: aprobación con tag a de comunidad '
            'repetido (NIP-72)';
      }
    } else {
      if (postA != null) {
        return 'invalid: aprobación con más de un tag a de '
            'post (NIP-72)';
      }
      // An addressable coordinate without `d` identifies
      // nothing; a replaceable one has an empty `d` by
      // definition.
      if (coord.kind >= 30000 && coord.kind < 40000 && coord.d.isEmpty) {
        return 'invalid: tag a de post direccionable sin d '
            '(NIP-72)';
      }
      postA = coord;
    }
  }
  if (communities.isEmpty) {
    return 'invalid: aprobación kind 4550 sin tag a de '
        'comunidad 34550 (NIP-72)';
  }
  final es = _tags(event, 'e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 ||
              !_hex64.hasMatch(es.single[1]) ||
              !_isValidHint(es.single)))) {
    return 'invalid: aprobación debe tener a lo sumo un tag e '
        'con id hex64 y relay hint ws(s) (NIP-72)';
  }
  if (es.isEmpty && postA == null) {
    return 'invalid: aprobación kind 4550 sin tag e ni tag a '
        'del post aprobado (NIP-72)';
  }
  final ps = _tags(event, 'p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      !_hex64.hasMatch(ps.single[1]) ||
      !_isValidHint(ps.single)) {
    return 'invalid: aprobación debe tener un solo tag p con '
        'el autor del post, hex64 y relay hint ws(s) (NIP-72)';
  }
  final ks = _tags(event, 'k');
  int? postKind;
  if (ks.isNotEmpty) {
    if (ks.length != 1 ||
        ks.single.length != 2 ||
        !_numericKind.hasMatch(ks.single[1]) ||
        int.parse(ks.single[1]) > 65535) {
      return 'invalid: tag k de aprobación debe ser único y '
          'el kind numérico del post (NIP-72)';
    }
    postKind = int.parse(ks.single[1]);
    if (postA != null && postKind != postA.kind) {
      return 'invalid: tag k $postKind no coincide con el '
          'kind ${postA.kind} del tag a del post (NIP-72)';
    }
  }

  // Embedded post: MUST with an `e` tag, optional
  // without it. If present, its signature verifies and
  // it matches `e`/`a`/`p`/`k`.
  final content = event.content.trim();
  if (content.isEmpty) {
    if (es.isNotEmpty) {
      return 'invalid: aprobación con tag e debe embeber el '
          'post completo en content (NIP-72)';
    }
    return null;
  }
  dynamic raw;
  try {
    raw = boundedJsonDecode(content);
  } catch (_) {
    return 'invalid: content de aprobación no es el JSON del '
        'post aprobado ni vacío (NIP-72)';
  }
  final embedded = Event.fromJson(raw);
  if (embedded == null) {
    return 'invalid: content de aprobación no es un evento '
        'válido (NIP-72)';
  }
  if (embedded.hasTag('-')) {
    return 'invalid: aprobación embebe un evento protegido '
        '(NIP-72/NIP-70)';
  }
  final embeddedReason = embedded.validate();
  if (embeddedReason != null) {
    return 'invalid: post embebido en la aprobación no '
        'verifica: $embeddedReason (NIP-72)';
  }
  if (es.isNotEmpty && embedded.id != es.single[1]) {
    return 'invalid: post embebido no es el del tag e (NIP-72)';
  }
  if (embedded.pubkey != ps.single[1]) {
    return 'invalid: post embebido no es del autor del tag p '
        '(NIP-72)';
  }
  if (postKind != null && embedded.kind != postKind) {
    return 'invalid: post embebido kind ${embedded.kind} no '
        'coincide con k=$postKind (NIP-72)';
  }
  if (postA != null &&
      (embedded.kind != postA.kind ||
          embedded.pubkey != postA.pubkey ||
          embedded.dIdentifier != postA.d)) {
    return 'invalid: post embebido no es el de la coordenada '
        'del tag a (NIP-72)';
  }
  return null;
}

/// Returns null when [event] is not a community
/// definition (kind 34550) or approval (kind 4550), or
/// when it is well formed under NIP-72; otherwise a
/// rejection reason starting with `invalid:`.
String? invalidCommunityReason(Event event) {
  if (event.kind == 34550) return _invalidDefinition(event);
  if (event.kind == 4550) return _invalidApproval(event);
  return null;
}
