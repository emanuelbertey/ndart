/// NIP-B7 Blossom, relay side: the author's replaceable
/// kind 10063 list of Blossom servers (BUD-03).
/// It requires at least one `server` tag holding the
/// full http(s) base URL of a server, in preference
/// order (the first one is the most trusted: the order
/// is stored as given and diffusion/queries preserve
/// it). No repeated server -- not even disguised with a
/// trailing slash or upper-case scheme/host -- and no
/// credentials, query or fragment: it is a base to
/// which the client appends a slash plus the sha256,
/// not a blob URL. The `content` is unused (BUD-03) but
/// is not rejected when present: it may carry private
/// encrypted NIP-51 items, which the relay does not
/// read. Whether the server exists or holds the blob is
/// up to the reading client; the relay downloads
/// nothing.
///
/// Client helpers (BUD-03): from a blob URL, the LAST
/// occurrence of 64 hex chars (the sha256) is extracted
/// and the alternative URLs are built on the servers in
/// the author's list, in order, keeping the extension
/// when the original URL ended in hash-dot-extension.
library;

import 'event.dart';

final _hex64InText = RegExp(r'[0-9a-f]{64}');
final _extension = RegExp(r'^[A-Za-z0-9]{1,10}$');

String _invalid(String detail) => 'invalid: $detail (NIP-B7)';

/// A valid Blossom server base URL, or null. Returns the
/// normalized form used to detect repeats: lower-case
/// scheme and host, no trailing slash in the path.
String? _normalizedBase(String value) {
  if (value.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host.toLowerCase()}$port$path';
}

/// Null when [event] is not kind 10063 or when the list
/// is well formed; otherwise the rejection reason.
String? invalidBlossomReason(Event event) {
  if (event.kind != 10063) return null;
  final servers = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'server') t,
  ];
  if (servers.isEmpty) {
    return _invalid(
      'lista Blossom 10063 exige al menos '
      'un tag server',
    );
  }
  final seen = <String>{};
  for (final tag in servers) {
    if (tag.length != 2) {
      return _invalid(
        'tag server debe ser '
        '["server", "<URL http(s) del servidor>"]',
      );
    }
    final base = _normalizedBase(tag[1]);
    if (base == null) {
      return _invalid(
        'tag server no es URL base http(s) '
        'de servidor Blossom: ${tag[1]}',
      );
    }
    if (!seen.add(base)) {
      return _invalid('servidor Blossom repetido: ${tag[1]}');
    }
  }
  return null;
}

/// The servers of a kind 10063 list, in preference order
/// (empty when the event is not kind 10063).
List<String> blossomServers(Event event) => event.kind != 10063
    ? const []
    : [
        for (final t in event.tags)
          if (t.length == 2 && t[0] == 'server') t[1],
      ];

/// The sha256 of a blob URL: the last occurrence of 64
/// lower-case hex chars (BUD-03), or null when there is
/// none.
String? blossomHashFromUrl(String url) {
  String? last;
  for (final m in _hex64InText.allMatches(url)) {
    last = m.group(0);
  }
  return last;
}

/// Alternative URLs to fetch the blob at [url] from the
/// [servers] in the author's list, in order and
/// without repeating a base: server base, slash, hash,
/// plus the extension when the original URL ended in
/// hash-dot-extension. Empty when the URL carries no
/// hash.
List<String> blossomAlternativeUrls(String url, List<String> servers) {
  final hash = blossomHashFromUrl(url);
  if (hash == null) return const [];
  var suffix = '';
  final hashEnd = url.lastIndexOf(hash) + hash.length;
  if (hashEnd < url.length && url[hashEnd] == '.') {
    final ext = url.substring(hashEnd + 1).split(RegExp(r'[/?#]')).first;
    if (_extension.hasMatch(ext)) suffix = '.$ext';
  }
  final urls = <String>[];
  final seen = <String>{};
  for (final server in servers) {
    final base = _normalizedBase(server);
    if (base == null || !seen.add(base)) continue;
    urls.add('$base/$hash$suffix');
  }
  return urls;
}
