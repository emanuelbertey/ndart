/// NIP-5A, relay side: static sites (nsites) served
/// from Blossom blobs. The relay hosts and downloads nothing:
/// it stores, broadcasts and filters the manifests, which is
/// what a host server reads to resolve a site.
///
/// Three kinds: root kind 15128 (replaceable, one site per
/// author, MUST NOT carry `d`), named kind 35128 (addressable,
/// `d` of 1-13 `[a-z0-9-]` characters not ending in `-`,
/// because it sits next to the 50 base36 characters of the
/// pubkey in the DNS label) and snapshot kind 5128 (regular,
/// freezes a version: it copies the manifest `path` tags,
/// carries exactly one `a` to its root/named manifest and
/// exactly one aggregate `x`; 5128 falls in the NIP-90 DVM
/// range 5000-5999 but is not a request, see dvm.dart).
///
/// Each manifest carries one or more
/// `["path", "/absolute/with-file.ext", "&lt;sha256 hex64&gt;"]`
/// tags with no repeated path (two hashes for the same path
/// would be ambiguous for the host). The
/// `["x", "&lt;hex64&gt;", "aggregate"]` tag is SHOULD on
/// root/named and MUST on the snapshot, and the relay
/// recomputes it: `hash space path` lines sorted
/// lexicographically, SHA-256 of the concatenated UTF-8. A
/// mismatched aggregate does not get in, because it would
/// index a version other than the one in the signed `path`
/// tags.
///
/// Copy: a root/named manifest copied from another carries
/// exactly one `a` (immediate parent) and one `A` (lineage
/// origin), 15128/35128 coordinates with an optional ws(s)
/// hint; without a copy neither appears, so both or neither,
/// and neither may point at the manifest itself. On the
/// snapshot `a` is mandatory and `A` only if the origin was
/// itself a copy, so there `A` is optional but unique when
/// present.
///
/// Optional tags: non-repeated Blossom `server` http(s) URLs,
/// unique non-empty `title`/`description`, a unique `source`
/// (https or a `nostr://` git URL, NIP-34) and repeatable
/// `["app", "&lt;kind&gt;:&lt;pubkey&gt;:&lt;d&gt;", "&lt;relay ws(s)&gt;"]`
/// without repeats, tying the site to an app descriptor (for
/// example 31990 NIP-89 or 32267 NIP-82). Example `content`
/// is empty but the spec does not require it: it is left
/// untouched. Unknown and common tags (`alt`, `client`, `t`,
/// expiration) pass through and are validated by their own
/// NIPs. Filters: `#d` for the named site, `#x` for the
/// version by aggregate, `#a` for snapshots and copies of a
/// manifest.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'event.dart';
import 'hex.dart';

/// Kind 5128: snapshot freezing one manifest version.
const kindSnapshotNsite = 5128;

/// Kind 15128: root manifest, one site per author, no `d` tag.
const kindRootNsite = 15128;

/// Kind 35128: named manifest, addressable by its `d` tag.
const kindNamedNsite = 35128;

String _invalid(String detail) => 'invalid: $detail (NIP-5A)';

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

bool _url(String value, Set<String> schemes) {
  if (value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

/// Named-site `d`: 1-13 chars of `[a-z0-9-]`, no trailing `-`.
bool _namedD(String d) {
  if (d.isEmpty || d.length > 13 || d.endsWith('-')) return false;
  for (final c in d.codeUnits) {
    final ok =
        (c >= 0x61 && c <= 0x7a) || // a-z
        (c >= 0x30 && c <= 0x39) || // 0-9
        c == 0x2d; // -
    if (!ok) return false;
  }
  return true;
}

/// Absolute path ending in a file with an extension, with no
/// empty, `.` or `..` segments and no blanks, controls or `?#\`.
bool _path(String path) {
  if (!path.startsWith('/') || path.length < 2) return false;
  for (final c in path.codeUnits) {
    if (c <= 0x20 || c == 0x7f || c == 0x5c || c == 0x3f || c == 0x23) {
      return false;
    }
  }
  final segments = path.substring(1).split('/');
  for (final s in segments) {
    if (s.isEmpty || s == '.' || s == '..') return false;
  }
  final file = segments.last;
  final dot = file.lastIndexOf('.');
  return dot > 0 && dot < file.length - 1;
}

/// Aggregate hash of the already validated `path`
/// tags, as the spec requires: sorted `hash space path`
/// lines each ending in a newline, SHA-256 over the UTF-8.
String nsiteAggregateHash(List<List<String>> paths) {
  final lines = [for (final t in paths) '${t[2]} ${t[1]}\n']..sort();
  return sha256.convert(utf8.encode(lines.join())).toString();
}

/// Manifest coordinate `15128:<pubkey>:` or
/// `35128:<pubkey>:<valid d>`, or null when it is neither.
String? _manifestCoordinate(List<String> tag, String name) {
  if (tag.length < 2 || tag.length > 3) {
    return 'tag $name debe ser ["$name", '
        '"15128|35128:<pubkey>:<d>", <hint ws(s) opcional>]';
  }
  if (tag.length == 3 && !_url(tag[2], {'ws', 'wss'})) {
    return 'hint del tag $name no es URL ws(s)';
  }
  final value = tag[1];
  final i1 = value.indexOf(':');
  final i2 = i1 < 0 ? -1 : value.indexOf(':', i1 + 1);
  if (i1 <= 0 || i2 < 0) {
    return 'tag $name no es coordenada de manifiesto nsite';
  }
  final kind = value.substring(0, i1);
  final pubkey = value.substring(i1 + 1, i2);
  final d = value.substring(i2 + 1);
  if (!isLowercaseHex(pubkey, 64) ||
      (kind == '$kindRootNsite' && d.isNotEmpty) ||
      (kind == '$kindNamedNsite' && !_namedD(d)) ||
      (kind != '$kindRootNsite' && kind != '$kindNamedNsite')) {
    return 'tag $name no es coordenada 15128/35128 de nsite';
  }
  return null;
}

/// Null when the event is not a NIP-5A
/// manifest/snapshot or when it is well formed; otherwise
/// the rejection reason.
String? invalidNsiteReason(Event event) {
  final kind = event.kind;
  if (kind != kindSnapshotNsite &&
      kind != kindRootNsite &&
      kind != kindNamedNsite) {
    return null;
  }
  final isSnapshot = kind == kindSnapshotNsite;

  // Identity: root with no d, named with a single canonical d,
  // regular snapshot with no d (its identity is the id).
  final ds = _tags(event, 'd');
  if (kind == kindNamedNsite) {
    if (ds.length != 1 || ds.single.length != 2 || !_namedD(ds.single[1])) {
      return _invalid(
        'sitio nombrado 35128 exige un solo tag d '
        'de 1-13 [a-z0-9-] sin terminar en -',
      );
    }
  } else if (ds.isNotEmpty) {
    return _invalid(
      kind == kindRootNsite
          ? 'sitio raíz 15128 no lleva tag d'
          : 'snapshot 5128 no lleva tag d',
    );
  }

  // path: one or more, absolute path with a file, hex64 hash,
  // no repeated path.
  final paths = _tags(event, 'path');
  if (paths.isEmpty) {
    return _invalid('manifiesto kind $kind sin tags path');
  }
  final seenPaths = <String>{};
  for (final tag in paths) {
    if (tag.length != 3) {
      return _invalid(
        'tag path debe ser '
        '["path", "/ruta/archivo.ext", "<sha256 hex64>"]',
      );
    }
    if (!_path(tag[1])) {
      return _invalid(
        'path "${tag[1]}" no es ruta absoluta '
        'terminada en archivo con extensión',
      );
    }
    if (!isLowercaseHex(tag[2], 64)) {
      return _invalid(
        'hash del path "${tag[1]}" no es '
        'sha256 hex64 en minúscula',
      );
    }
    if (!seenPaths.add(tag[1])) {
      return _invalid('path "${tag[1]}" repetido');
    }
  }

  // Aggregate x: MUST on the snapshot, SHOULD on root/named;
  // when present, exactly one and it must match the paths.
  final xs = _tags(event, 'x');
  if (isSnapshot && xs.length != 1) {
    return _invalid(
      'snapshot 5128 exige exactamente un tag '
      'x aggregate',
    );
  }
  if (xs.length > 1) {
    return _invalid('tag x aggregate duplicado');
  }
  if (xs.isNotEmpty) {
    final x = xs.single;
    if (x.length != 3 || x[2] != 'aggregate' || !isLowercaseHex(x[1], 64)) {
      return _invalid(
        'tag x debe ser '
        '["x", "<sha256 hex64>", "aggregate"]',
      );
    }
    if (x[1] != nsiteAggregateHash(paths)) {
      return _invalid(
        'x aggregate no coincide con el hash '
        'de los tags path',
      );
    }
  }

  // a/A: snapshot with mandatory a and optional A; copied
  // root/named with both, no copy with neither.
  final as = _tags(event, 'a');
  final origins = _tags(event, 'A');
  if (isSnapshot) {
    if (as.length != 1) {
      return _invalid(
        'snapshot 5128 exige exactamente un tag a '
        'a su manifiesto 15128/35128',
      );
    }
    if (origins.length > 1) {
      return _invalid('tag A duplicado en snapshot 5128');
    }
  } else if (as.length != origins.length || as.length > 1) {
    return _invalid(
      'sitio copiado lleva exactamente un tag a '
      '(padre) y un tag A (origen); sin copia, ninguno',
    );
  }
  for (final (name, tags) in [('a', as), ('A', origins)]) {
    for (final tag in tags) {
      final reason = _manifestCoordinate(tag, name);
      if (reason != null) return _invalid(reason);
    }
  }
  if (!isSnapshot && as.isNotEmpty) {
    final own = kind == kindRootNsite
        ? '$kindRootNsite:${event.pubkey}:'
        : '$kindNamedNsite:${event.pubkey}:${ds.single[1]}';
    if (as.single[1] == own || origins.single[1] == own) {
      return _invalid(
        'un sitio copiado no puede ser su propio '
        'padre ni su propio origen',
      );
    }
  }

  // Blossom server: http(s), no repeats.
  final servers = <String>{};
  for (final tag in _tags(event, 'server')) {
    if (tag.length != 2 || !_url(tag[1], {'http', 'https'})) {
      return _invalid(
        'tag server debe ser '
        '["server", "<URL http(s) Blossom>"]',
      );
    }
    if (!servers.add(tag[1])) {
      return _invalid('tag server repetido: ${tag[1]}');
    }
  }

  // title/description/source: unique when present.
  for (final name in ['title', 'description', 'source']) {
    final tags = _tags(event, name);
    if (tags.length > 1) {
      return _invalid('tag $name duplicado');
    }
    if (tags.isEmpty) continue;
    final tag = tags.single;
    if (tag.length != 2 || tag[1].trim().isEmpty) {
      return _invalid(
        'tag $name debe ser ["$name", <valor>] '
        'no vacío',
      );
    }
    if (name == 'title' && tag[1].codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
      return _invalid('title de una sola línea, sin controles');
    }
    if (name == 'source' &&
        !_url(tag[1], {'https'}) &&
        !(tag[1].startsWith('nostr://') &&
            tag[1].length > 'nostr://'.length &&
            !tag[1].contains(RegExp(r'\s')))) {
      return _invalid('source debe ser URL https o git nostr://');
    }
  }

  // app: addressable coordinate + relay hint, no repeats.
  final apps = <String>{};
  for (final tag in _tags(event, 'app')) {
    if (tag.length != 3 || !_url(tag[2], {'ws', 'wss'})) {
      return _invalid(
        'tag app debe ser '
        '["app", "<kind>:<pubkey>:<d>", "<relay ws(s)>"]',
      );
    }
    final value = tag[1];
    final i1 = value.indexOf(':');
    final i2 = i1 < 0 ? -1 : value.indexOf(':', i1 + 1);
    final kindApp = i1 <= 0 ? null : int.tryParse(value.substring(0, i1));
    if (i2 < 0 ||
        kindApp == null ||
        kindApp < 30000 ||
        kindApp > 39999 ||
        !isLowercaseHex(value.substring(i1 + 1, i2), 64) ||
        value.substring(i2 + 1).isEmpty) {
      return _invalid(
        'tag app no es coordenada direccionable '
        'kind:pubkey:d',
      );
    }
    if (!apps.add(value)) {
      return _invalid('tag app repetido: $value');
    }
  }
  return null;
}
