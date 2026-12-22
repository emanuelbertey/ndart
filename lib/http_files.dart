/// NIP-96 HTTP File Storage, relay side. The relay
/// stores and broadcasts the author's replaceable kind 10096
/// file-server list (`server` tags holding base http(s) URLs
/// in order of preference, no duplicates, credentials, query
/// or fragment); it is not a file server itself and downloads
/// nothing. The spec is unrecommended in favour of NIP-B7
/// (Blossom). Client helpers below build the well-known
/// discovery URL, parse and validate its JSON (including the
/// relay delegation form), build download/delete/list URLs,
/// and parse the upload response with its `nip94_event`.
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _extension = RegExp(r'^[A-Za-z0-9]{1,10}$');
final _mime = RegExp(r'^[a-z0-9!#$&^_.+\-]+/(\*|[a-z0-9!#$&^_.+\-]+)$');

String _invalid(String detail) => 'invalid: $detail (NIP-96)';

/// A valid file-server base URL, or null. Returns the
/// normalized form used to detect duplicates and build
/// paths: scheme and host lowercased, no trailing slash
/// on the path.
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

/// Rejection reason for a malformed kind 10096
/// file-server list, or null when the event is not kind
/// 10096 or the list is well formed.
String? invalidHttpFilesReason(Event event) {
  if (event.kind != 10096) return null;
  final servers = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'server') t,
  ];
  if (servers.isEmpty) {
    return _invalid(
      'lista de servidores de archivos 10096 '
      'exige al menos un tag server',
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
        'de servidor de archivos: ${tag[1]}',
      );
    }
    if (!seen.add(base)) {
      return _invalid('servidor de archivos repetido: ${tag[1]}');
    }
  }
  return null;
}

/// The servers of a kind 10096 list in order of
/// preference (empty when the event is not kind 10096).
List<String> httpFileServers(Event event) => event.kind != 10096
    ? const []
    : [
        for (final t in event.tags)
          if (t.length == 2 && t[0] == 'server') t[1],
      ];

/// Discovery-document URL for a listed server, or
/// null when the base URL is not valid.
String? nip96WellKnownUrl(String server) {
  final base = _normalizedBase(server);
  return base == null ? null : '$base/.well-known/nostr/nip96.json';
}

/// A validated `/.well-known/nostr/nip96.json`
/// document. When [delegatedTo] is set, a relay is delegating
/// to another server: [apiUrl] is empty and no other field
/// is present (spec, "Relay Hints").
class HttpFileServer {
  const HttpFileServer({
    required this.apiUrl,
    this.downloadUrl,
    this.delegatedTo,
    this.supportedNips = const [],
    this.tosUrl,
    this.contentTypes = const [],
    this.freePlanMaxBytes,
    this.freePlanRequiresNip98,
  });

  /// Upload/delete base (and download base when
  /// there is no [downloadUrl]). Empty only when delegating.
  final String apiUrl;

  /// Download base, when the server declares a
  /// different one.
  final String? downloadUrl;

  /// The server a relay delegates to, when this is
  /// a delegation.
  final String? delegatedTo;

  /// NIPs the server declares in supported_nips.
  final List<int> supportedNips;

  /// Terms-of-service URL, when declared.
  final String? tosUrl;

  /// MIME content types the server accepts.
  final List<String> contentTypes;

  /// The `free` plan when present: byte cap (null
  /// means undeclared) and whether NIP-98 auth is required
  /// (defaults to true).
  final int? freePlanMaxBytes;
  final bool? freePlanRequiresNip98;

  /// True when this document only delegates to
  /// another server.
  bool get isDelegation => delegatedTo != null;

  /// Effective download base: [downloadUrl] or
  /// [apiUrl].
  String get downloadBase =>
      (downloadUrl == null || downloadUrl!.isEmpty) ? apiUrl : downloadUrl!;
}

/// Parses and validates the well-known JSON; null
/// when it does not match the spec shape (api_url required,
/// delegation with no extra fields, base http(s) URLs,
/// integer supported_nips, MIME content_types with an
/// optional wildcard, sane free-plan caps).
HttpFileServer? httpFileServerFromJson(Object? json) {
  if (json is! Map) return null;
  final apiUrl = json['api_url'];
  if (apiUrl is! String) return null;

  final delegatedTo = json['delegated_to_url'];
  if (delegatedTo != null) {
    // Delegation: empty api_url, an http(s) base delegate
    // and no other field, not even an empty download_url.
    if (delegatedTo is! String ||
        apiUrl.isNotEmpty ||
        json.length != 2 ||
        _normalizedBase(delegatedTo) == null) {
      return null;
    }
    return HttpFileServer(apiUrl: '', delegatedTo: delegatedTo);
  }
  if (_normalizedBase(apiUrl) == null) return null;

  String? optionalUrl(String key) {
    final value = json[key];
    if (value == null) return null;
    if (value is! String) return null;
    // Empty download_url = download from api_url (spec).
    if (value.isEmpty && key == 'download_url') return '';
    return _normalizedBase(value) == null ? null : value;
  }

  final downloadUrl = optionalUrl('download_url');
  if (json.containsKey('download_url') && downloadUrl == null) return null;
  final tosUrl = optionalUrl('tos_url');
  if (json.containsKey('tos_url') && tosUrl == null) return null;

  final nips = <int>[];
  final nipsJson = json['supported_nips'];
  if (nipsJson != null) {
    if (nipsJson is! List) return null;
    for (final n in nipsJson) {
      if (n is! int || n < 0) return null;
      nips.add(n);
    }
  }

  final types = <String>[];
  final typesJson = json['content_types'];
  if (typesJson != null) {
    if (typesJson is! List) return null;
    for (final t in typesJson) {
      if (t is! String || !_mime.hasMatch(t)) return null;
      types.add(t);
    }
  }

  int? maxBytes;
  bool? requiresNip98;
  final plans = json['plans'];
  if (plans != null) {
    if (plans is! Map) return null;
    final free = plans['free'];
    if (free != null) {
      if (free is! Map) return null;
      final cap = free['max_byte_size'];
      if (cap != null) {
        if (cap is! int || cap <= 0) return null;
        maxBytes = cap;
      }
      final required = free['is_nip98_required'];
      if (required != null) {
        if (required is! bool) return null;
        requiresNip98 = required;
      }
      final expiration = free['file_expiration'];
      if (expiration != null &&
          (expiration is! List ||
              expiration.length != 2 ||
              expiration.any((d) => d is! int || d < 0))) {
        return null;
      }
    }
  }

  return HttpFileServer(
    apiUrl: apiUrl,
    downloadUrl: downloadUrl,
    supportedNips: nips,
    tosUrl: tosUrl,
    contentTypes: types,
    freePlanMaxBytes: maxBytes,
    freePlanRequiresNip98: requiresNip98,
  );
}

String? _hashUrl(String base, String hash, String? extension) {
  final normalized = _normalizedBase(base);
  if (normalized == null || !_hex64.hasMatch(hash)) return null;
  if (extension != null && !_extension.hasMatch(extension)) return null;
  return '$normalized/$hash${extension == null ? '' : '.$extension'}';
}

/// Standard download URL, built from the download
/// (or api) base plus the SHA-256 of the ORIGINAL file
/// (`ox`), not of the transformed one. Null when the base,
/// hash or extension do not check out.
String? nip96DownloadUrl(
  HttpFileServer server,
  String originalHash, {
  String? extension,
}) => server.isDelegation
    ? null
    : _hashUrl(server.downloadBase, originalHash, extension);

/// Delete URL (NIP-98 auth; owner only, and when
/// several users uploaded the same hash it only leaves the
/// owners list).
String? nip96DeletionUrl(
  HttpFileServer server,
  String originalHash, {
  String? extension,
}) => server.isDelegation
    ? null
    : _hashUrl(server.apiUrl, originalHash, extension);

/// Own-files listing URL (NIP-98 auth), with
/// optional page and count.
String? nip96ListingUrl(HttpFileServer server, {int page = 0, int count = 0}) {
  if (server.isDelegation || page < 0 || count < 0) return null;
  final base = _normalizedBase(server.apiUrl);
  if (base == null) return null;
  final query = [if (page > 0) 'page=$page', if (count > 0) 'count=$count'];
  return query.isEmpty ? base : '$base?${query.join('&')}';
}

/// A validated upload response: `status` success
/// with its `nip94_event` (`url`/`ox` tags required), or an
/// error without an event.
class Nip96UploadResponse {
  const Nip96UploadResponse({
    required this.success,
    required this.message,
    this.url,
    this.originalHash,
    this.storedHash,
    this.mime,
    this.size,
  });

  /// True when the upload succeeded.
  final bool success;

  /// Human-readable message from the server.
  final String message;

  /// Download URL and SHA-256 of the original
  /// (`ox`); always present on success. [storedHash]
  /// (`x`) is the hash after transformation: equal to
  /// [originalHash] when the server transformed nothing.
  final String? url;
  final String? originalHash;
  final String? storedHash;

  /// MIME type of the stored file (`m` tag).
  final String? mime;

  /// Size in bytes of the stored file (`size` tag).
  final int? size;
}

/// Parses the upload JSON response; null when it
/// does not check out (unknown status, success without a
/// nip94_event or without sane url/ox, non-hex64 x,
/// non-numeric size).
Nip96UploadResponse? nip96UploadResponseFromJson(Object? json) {
  if (json is! Map) return null;
  final status = json['status'];
  final message = json['message'];
  if (status is! String || message is! String) return null;
  if (status == 'error') {
    return Nip96UploadResponse(success: false, message: message);
  }
  if (status != 'success') return null;
  final event = json['nip94_event'];
  if (event is! Map || event['tags'] is! List) return null;
  String? tag(String name) {
    String? value;
    for (final t in event['tags'] as List) {
      if (t is! List || t.length < 2 || t[0] != name) continue;
      if (value != null || t[1] is! String) return null;
      value = t[1] as String;
    }
    return value;
  }

  final url = tag('url');
  final ox = tag('ox');
  // url is a file URL, not a base: http(s) with a host is enough.
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      url!.contains(RegExp(r'\s')) ||
      ox == null ||
      !_hex64.hasMatch(ox)) {
    return null;
  }
  final x = tag('x');
  if (x != null && !_hex64.hasMatch(x)) return null;
  final mime = tag('m');
  if (mime != null && !_mime.hasMatch(mime)) return null;
  int? size;
  final sizeTag = tag('size');
  if (sizeTag != null) {
    size = int.tryParse(sizeTag);
    if (size == null || size < 0) return null;
  }
  return Nip96UploadResponse(
    success: true,
    message: message,
    url: url,
    originalHash: ox,
    storedHash: x,
    mime: mime,
    size: size,
  );
}
