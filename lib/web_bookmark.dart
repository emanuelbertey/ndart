/// NIP-B0, relay side: web bookmarks of kind 39701
/// (addressable: replaced per author+kind+`d`, filtered
/// by `#d`/`#t` through NIP-01/SQLite). The `d` tag is
/// the bookmarked URI and, when the scheme is https, it
/// drops everything before the hostname
/// (`alice.blog/post`, not `https://alice.blog/post`),
/// so a client asks for a URI's bookmark with a single
/// canonical `#d`. Other schemes keep the full URI
/// (`http://…`, `gemini://…`), because without a scheme
/// they could not be told apart from implicit https.
/// The `content` is the description (it may be empty)
/// and the spec tags are `t` topics (validated as
/// hashtags by profile.dart, as in any kind),
/// `published_at` for first publication and `title` for
/// the link title.
///
/// The relay validates the shape and that `d` is
/// canonical (lowercase host, no credentials: a `d`
/// with userinfo would leak the password to every
/// subscriber and would never match the `#d` a client
/// builds); fetching the page, resolving the title or
/// following redirects is the client's job. Replies go
/// through kind 1111 comments (NIP-22, already
/// supported with root `A`/`K=39701`). Unknown tags
/// pass through.
library;

import 'event.dart';

final _control = RegExp(r'[\x00-\x1f\x7f]');
final _scheme = RegExp(r'^[a-z][a-z0-9+.-]*$');
final _hostLabel = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$');
final _digits = RegExp(r'^(0|[1-9]\d*)$');

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

String _invalid(String detail) => 'invalid: $detail (NIP-B0)';

/// Canonical host[:port]: lowercase, DNS labels or IPv4,
/// port 1..65535 if present. No userinfo.
bool _isCanonicalHost(String hostPort) {
  var host = hostPort;
  final colon = hostPort.lastIndexOf(':');
  if (colon >= 0) {
    host = hostPort.substring(0, colon);
    final port = int.tryParse(hostPort.substring(colon + 1));
    if (port == null || port < 1 || port > 65535) return false;
  }
  if (host.isEmpty || host.length > 253 || host.contains('@')) {
    return false;
  }
  // IPv4: four octets; if every label is a number, it
  // must be a valid IPv4 and not a stray numeric host
  // that a client would resolve differently.
  final labels = host.split('.');
  if (labels.every((e) => int.tryParse(e) != null)) {
    return labels.length == 4 &&
        labels.every((e) {
          final n = int.parse(e);
          return n >= 0 && n <= 255 && e == '$n';
        });
  }
  return labels.every(
    (e) => e.isNotEmpty && e.length <= 63 && _hostLabel.hasMatch(e),
  );
}

/// The `d` as a canonical bookmark URI, or the reason.
String? _dReason(String d) {
  if (d.isEmpty ||
      d.trim() != d ||
      _control.hasMatch(d) ||
      d.contains(' ') ||
      d.contains(r'\')) {
    return _invalid(
      'tag d debe ser la URI marcada, sin '
      'espacios ni controles',
    );
  }
  final schemeEnd = d.indexOf('://');
  if (schemeEnd >= 0) {
    final scheme = d.substring(0, schemeEnd);
    if (!_scheme.hasMatch(scheme)) {
      return _invalid(
        'esquema de la URI del tag d en '
        'minúscula, p. ej. http://',
      );
    }
    if (scheme == 'https') {
      return _invalid(
        'tag d https va sin esquema ni //: '
        'solo desde el hostname',
      );
    }
    final rest = d.substring(schemeEnd + 3);
    final hostEnd = rest.indexOf(RegExp(r'[/?#]'));
    final host = hostEnd < 0 ? rest : rest.substring(0, hostEnd);
    if (!_isCanonicalHost(host)) {
      return _invalid(
        'hostname del tag d no es canónico '
        '(minúscula, sin credenciales, puerto válido)',
      );
    }
    return null;
  }
  if (d.startsWith('//')) {
    return _invalid(
      'tag d https va sin //: solo desde '
      'el hostname',
    );
  }
  // No scheme = implicit https: the first segment is
  // the hostname (a single label is fine:
  // intranet/localhost).
  final hostEnd = d.indexOf(RegExp(r'[/?#]'));
  final host = hostEnd < 0 ? d : d.substring(0, hostEnd);
  if (!_isCanonicalHost(host)) {
    return _invalid(
      'tag d debe empezar por el hostname '
      'canónico de la URI (https implícito)',
    );
  }
  return null;
}

/// Optional single tag `["name", value]`; returns the
/// value or null leaving the reason in [reason].
({String? value, String? reason}) _single(Event event, String name) {
  final tags = _tags(event, name);
  if (tags.isEmpty) return (value: null, reason: null);
  if (tags.length > 1 ||
      tags.single.length != 2 ||
      tags.single[1].trim().isEmpty ||
      _control.hasMatch(tags.single[1])) {
    return (
      value: null,
      reason: _invalid(
        'tag $name debe ser único y '
        'no vacío',
      ),
    );
  }
  return (value: tags.single[1], reason: null);
}

/// Returns null when the event is not a web bookmark or
/// when it is well formed; otherwise the rejection
/// reason. Only kind 39701 is checked.
String? invalidWebBookmarkReason(Event event) {
  if (event.kind != 39701) return null;

  final ds = _tags(event, 'd');
  if (ds.length != 1 || ds.single.length != 2) {
    return _invalid(
      'marcador kind 39701 exige '
      'exactamente un tag d con la URI',
    );
  }
  final dReason = _dReason(ds.single[1]);
  if (dReason != null) return dReason;

  final title = _single(event, 'title');
  if (title.reason != null) return title.reason;

  final published = _single(event, 'published_at');
  if (published.reason != null) return published.reason;
  if (published.value != null) {
    final value = published.value!;
    final when = _digits.hasMatch(value) ? int.tryParse(value) : null;
    if (when == null || when <= 0) {
      return _invalid(
        'tag published_at debe ser el '
        'timestamp Unix en segundos de la primera '
        'publicación',
      );
    }
    if (when > event.createdAt) {
      return _invalid(
        'tag published_at posterior al '
        'created_at del marcador',
      );
    }
  }

  // `t` topics without repeats (the hashtag shape is
  // validated by profile.dart): a repeated `t` adds
  // nothing and dirties the #t index.
  final topics = <String>{};
  for (final t in _tags(event, 't')) {
    if (t.length >= 2 && !topics.add(t[1])) {
      return _invalid('tag t repetido ${t[1]}');
    }
  }
  return null;
}
