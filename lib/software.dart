/// NIP-82, relay side: software applications. The
/// listing is the addressable kind 32267 (`d` app id, `name`,
/// Appendix A platform `f` tags, `summary`/`icon`/`image`/
/// `t`/`url`/`repository`/`a` to a NIP-34 repository/
/// SPDX `license`), the release is the addressable kind
/// 30063 (`i` app id and `version` joined in `d` with `@`,
/// channel `c`, platform `f` tags and asset `e` tags), the
/// asset is kind 3063 (`i`/`x` SHA-256/`version`/Appendix C
/// MIME `m`/`f`, plus optional `url`/`size` and more;
/// Android requires `version_code` and an APK requires
/// `apk_certificate_hash`), the curation set is the
/// addressable kind 30267 (NIP-51 with a platform `f` and
/// `a` tags only to 32267 listings), the identity proof is
/// the addressable kind 30509 (`d` X.509 certificate hash,
/// base64 `signature`, `expiry` after the event, optional
/// `revoked`) and the relay catalog is the replaceable kind
/// 10067 (ws(s) `r` tags with an optional `read`/`write`
/// marker, private relays encrypted in `content` as in
/// NIP-51).
///
/// The relay validates the shape, stores and broadcasts:
/// checking the certificate signature against the APK,
/// that the `x` hash matches the downloaded file, or that
/// a release points at real assets is up to the installing
/// client. The `i` of 30063/3063 is an app identifier, not
/// NIP-73 external content, and the `r` of 10067 is a ws(s)
/// relay, not a NIP-24 web URL (those exemptions live in
/// external_content.dart and profile.dart). Unknown tags
/// pass through.
library;

import 'dart:convert';

import 'event.dart';
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _control = RegExp(r'[\x00-\x1f\x7f]');
final _spaces = RegExp(r'\s');
final _version = RegExp(r'^v?[0-9A-Za-z]+([.\-_+][0-9A-Za-z]+)*$');
final _channel = RegExp(r'^[a-z0-9][a-z0-9_-]*$');
final _positiveInt = RegExp(r'^[1-9][0-9]*$');
final _spdx = RegExp(r'^[A-Za-z0-9][A-Za-z0-9.+-]*$');
final _nipId = RegExp(r'^[0-9A-Za-z]{1,4}$');
final _commit = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');
final _scpGit = RegExp(r'^[^@\s]+@[^:\s]+:.+$');

/// Appendix A: platform identifiers.
const _platforms = {
  'android-arm64-v8a',
  'android-armeabi-v7a',
  'android-x86',
  'android-x86_64',
  'darwin-arm64',
  'darwin-x86_64',
  'linux-aarch64',
  'linux-x86_64',
  'linux-armv7l',
  'linux-riscv64',
  'windows-aarch64',
  'windows-x86_64',
  'ios-arm64',
  'freebsd-x86_64',
  'freebsd-aarch64',
  'wasm32',
  'wasm64',
  'wasi-wasm32',
  'wasi-wasm64',
};

/// Appendix C: installable/executable asset MIME types.
/// Generic archives (zip/gzip) and packages with
/// dependencies (.deb/.rpm) are outside the spec.
const _mimes = {
  'application/vnd.android.package-archive',
  'application/vnd.apple.ipa',
  'application/x-apple-diskimage',
  'application/vnd.apple.installer+xml',
  'application/x-msi',
  'application/vnd.appimage',
  'application/vnd.flatpak',
  'application/vnd.oci.image.manifest.v1+json',
  'application/x-executable',
  'application/x-mach-binary',
  'application/vnd.microsoft.portable-executable',
  'application/vsix',
  'application/x-chrome-extension',
  'application/x-xpinstall',
  'application/wasm',
  'application/webbundle',
};

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

bool _urlWithHost(String value, Set<String> schemes) {
  if (_control.hasMatch(value) || value.contains(' ')) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      schemes.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Relay hint at position 2 of an `a`/`e` tag: absent or
/// empty is fine; when present it is a ws(s) URL.
bool _validHint(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || _urlWithHost(tag[2], {'ws', 'wss'});

/// Single non-empty `["name", value]` tag; returns the
/// value, or null leaving the reason in [reason].
({String? value, String? reason}) _single(
  Event event,
  String name, {
  required bool requiredValue,
  required String description,
}) {
  final tags = _tags(event, name);
  if (tags.isEmpty) {
    return requiredValue
        ? (
            value: null,
            reason:
                'invalid: kind ${event.kind} exige un tag '
                '$name ($description) (NIP-82)',
          )
        : (value: null, reason: null);
  }
  if (tags.length > 1 ||
      tags.single.length != 2 ||
      tags.single[1].isEmpty ||
      _control.hasMatch(tags.single[1])) {
    return (
      value: null,
      reason:
          'invalid: tag $name debe ser único y no vacío '
          '($description) (NIP-82)',
    );
  }
  return (value: tags.single[1], reason: null);
}

/// App id: any string per the spec (reverse domain
/// recommended), but with no spaces or `@` so the release
/// `d` (`<app-id>@<version>`) can be split unambiguously.
bool _validAppId(String value) =>
    value.isNotEmpty &&
    !value.contains('@') &&
    !_spaces.hasMatch(value) &&
    !_control.hasMatch(value);

/// `f` platforms: at least one (or exactly one when
/// [exactlyOne]), from Appendix A, with no repeats.
String? _invalidPlatforms(Event event, {bool exactlyOne = false}) {
  final fs = _tags(event, 'f');
  if (fs.isEmpty || (exactlyOne && fs.length != 1)) {
    return 'invalid: kind ${event.kind} exige '
        '${exactlyOne ? 'un solo' : 'al menos un'} tag f '
        'de plataforma (NIP-82)';
  }
  final seen = <String>{};
  for (final f in fs) {
    if (f.length != 2 || !_platforms.contains(f[1])) {
      return 'invalid: plataforma f "${f.length > 1 ? f[1] : ''}" '
          'no es del Apéndice A (NIP-82)';
    }
    if (!seen.add(f[1])) {
      return 'invalid: plataforma f repetida ${f[1]} (NIP-82)';
    }
  }
  return null;
}

/// Already-split `kind:pubkey:d` coordinate; the `d` may
/// contain `:` inside. Null when it does not have that shape.
({int kind, String pubkey, String d})? _coordinate(String value) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0) return null;
  final kind = int.tryParse(value.substring(0, i1));
  if (kind == null || kind < 0 || kind > 65535) return null;
  final pubkey = value.substring(i1 + 1, i2);
  if (!_hex64.hasMatch(pubkey)) return null;
  return (kind: kind, pubkey: pubkey, d: value.substring(i2 + 1));
}

String? _invalidListing(Event event) {
  final d = _single(
    event,
    'd',
    requiredValue: true,
    description: 'id de la app',
  );
  if (d.reason != null) return d.reason;
  if (!_validAppId(d.value!)) {
    return 'invalid: d de la ficha debe ser el id de la app, '
        'sin espacios ni @ (NIP-82)';
  }
  final name = _single(
    event,
    'name',
    requiredValue: true,
    description: 'nombre',
  );
  if (name.reason != null) return name.reason;
  final fReason = _invalidPlatforms(event);
  if (fReason != null) return fReason;
  final summary = _single(
    event,
    'summary',
    requiredValue: false,
    description: 'resumen',
  );
  if (summary.reason != null) return summary.reason;
  final icon = _single(
    event,
    'icon',
    requiredValue: false,
    description: 'icono',
  );
  if (icon.reason != null) return icon.reason;
  if (icon.value != null && !_urlWithHost(icon.value!, {'http', 'https'})) {
    return 'invalid: tag icon debe ser URL http(s) (NIP-82)';
  }
  final images = <String>{};
  for (final image in _tags(event, 'image')) {
    if (image.length != 2 || !_urlWithHost(image[1], {'http', 'https'})) {
      return 'invalid: tag image debe ser '
          '["image", <url http(s)>] (NIP-82)';
    }
    if (!images.add(image[1])) {
      return 'invalid: tag image repetido (NIP-82)';
    }
  }
  final url = _single(event, 'url', requiredValue: false, description: 'web');
  if (url.reason != null) return url.reason;
  if (url.value != null && !_urlWithHost(url.value!, {'http', 'https'})) {
    return 'invalid: tag url debe ser URL http(s) (NIP-82)';
  }
  final repo = _single(
    event,
    'repository',
    requiredValue: false,
    description: 'repo clonable',
  );
  if (repo.reason != null) return repo.reason;
  if (repo.value != null &&
      !_urlWithHost(repo.value!, {'https', 'git', 'ssh'}) &&
      !_scpGit.hasMatch(repo.value!)) {
    return 'invalid: tag repository debe ser una URL que '
        'git clone acepte (https/git/ssh o git@host:path) '
        '(NIP-82)';
  }
  // Optional pointer to the NIP-34 repo: 30617 coordinates only.
  final repos = <String>{};
  for (final a in _tags(event, 'a')) {
    if (a.length < 2 || !_validHint(a)) {
      return 'invalid: tag a de la ficha sin coordenada o con '
          'relay hint que no es ws(s) (NIP-82)';
    }
    final coord = _coordinate(a[1]);
    if (coord == null || coord.kind != 30617 || coord.d.isEmpty) {
      return 'invalid: tag a de la ficha solo apunta a un repo '
          '30617:<pubkey>:<repo-id> (NIP-82)';
    }
    if (!repos.add(a[1])) {
      return 'invalid: tag a de repo repetido (NIP-82)';
    }
  }
  final license = _single(
    event,
    'license',
    requiredValue: false,
    description: 'SPDX',
  );
  if (license.reason != null) return license.reason;
  if (license.value != null && !_spdx.hasMatch(license.value!)) {
    return 'invalid: tag license debe ser un id SPDX (NIP-82)';
  }
  return null;
}

String? _invalidRelease(Event event) {
  final i = _single(
    event,
    'i',
    requiredValue: true,
    description: 'id de la app',
  );
  if (i.reason != null) return i.reason;
  if (!_validAppId(i.value!)) {
    return 'invalid: i del release debe ser el id de la app, '
        'sin espacios ni @ (NIP-82)';
  }
  final version = _single(
    event,
    'version',
    requiredValue: true,
    description: 'versión',
  );
  if (version.reason != null) return version.reason;
  if (!_version.hasMatch(version.value!)) {
    return 'invalid: version del release mal formada (NIP-82)';
  }
  final d = _single(
    event,
    'd',
    requiredValue: true,
    description: 'app@versión',
  );
  if (d.reason != null) return d.reason;
  if (d.value != '${i.value}@${version.value}') {
    return 'invalid: d del release debe ser '
        '<app-id>@<version> de sus tags i/version (NIP-82)';
  }
  final c = _single(event, 'c', requiredValue: true, description: 'canal');
  if (c.reason != null) return c.reason;
  if (!_channel.hasMatch(c.value!)) {
    return 'invalid: canal c debe ser main/beta/nightly/dev '
        'o un id custom en minúsculas (NIP-82)';
  }
  final fReason = _invalidPlatforms(event);
  if (fReason != null) return fReason;
  final assets = <String>{};
  for (final e in _tags(event, 'e')) {
    if (e.length < 2 || !_hex64.hasMatch(e[1]) || !_validHint(e)) {
      return 'invalid: tag e del release debe ser '
          '["e", <id de asset hex64>, <relay hint ws(s)>] '
          '(NIP-82)';
    }
    if (!assets.add(e[1])) {
      return 'invalid: asset e repetido en el release (NIP-82)';
    }
  }
  if (assets.isEmpty) {
    return 'invalid: release sin tags e de assets (NIP-82)';
  }
  return null;
}

String? _invalidAsset(Event event) {
  final i = _single(
    event,
    'i',
    requiredValue: true,
    description: 'id de la app',
  );
  if (i.reason != null) return i.reason;
  if (!_validAppId(i.value!)) {
    return 'invalid: i del asset debe ser el id de la app, '
        'sin espacios ni @ (NIP-82)';
  }
  final x = _single(event, 'x', requiredValue: true, description: 'SHA-256');
  if (x.reason != null) return x.reason;
  if (!_hex64.hasMatch(x.value!)) {
    return 'invalid: x del asset debe ser el SHA-256 hex64 '
        'del archivo (NIP-82)';
  }
  final version = _single(
    event,
    'version',
    requiredValue: true,
    description: 'versión',
  );
  if (version.reason != null) return version.reason;
  if (!_version.hasMatch(version.value!)) {
    return 'invalid: version del asset mal formada (NIP-82)';
  }
  final m = _single(event, 'm', requiredValue: true, description: 'MIME');
  if (m.reason != null) return m.reason;
  if (!_mimes.contains(m.value)) {
    return 'invalid: m del asset no es un MIME instalable '
        'del Apéndice C (NIP-82)';
  }
  final fReason = _invalidPlatforms(event);
  if (fReason != null) return fReason;
  final platforms = [for (final f in _tags(event, 'f')) f[1]];
  final urls = <String>{};
  for (final url in _tags(event, 'url')) {
    if (url.length != 2 || !_urlWithHost(url[1], {'http', 'https'})) {
      return 'invalid: tag url del asset debe ser '
          '["url", <url http(s)>] (NIP-82)';
    }
    if (!urls.add(url[1])) {
      return 'invalid: tag url del asset repetido (NIP-82)';
    }
  }
  for (final name in ['size', 'version_code', 'min_allowed_version_code']) {
    final tag = _single(
      event,
      name,
      requiredValue: false,
      description: 'entero positivo',
    );
    if (tag.reason != null) return tag.reason;
    if (tag.value != null && !_positiveInt.hasMatch(tag.value!)) {
      return 'invalid: tag $name del asset debe ser un '
          'entero positivo (NIP-82)';
    }
  }
  for (final name in [
    'min_platform_version',
    'target_platform_version',
    'variant',
    'filename',
    'min_allowed_version',
  ]) {
    final tag = _single(
      event,
      name,
      requiredValue: false,
      description: 'opcional',
    );
    if (tag.reason != null) return tag.reason;
    if (tag.value != null && (name == 'filename' && tag.value!.contains('/'))) {
      return 'invalid: filename del asset es el nombre '
          'original, sin ruta (NIP-82)';
    }
    if (tag.value != null &&
        name == 'min_allowed_version' &&
        !_version.hasMatch(tag.value!)) {
      return 'invalid: min_allowed_version mal formada (NIP-82)';
    }
  }
  final nips = <String>{};
  for (final nip in _tags(event, 'supported_nip')) {
    if (nip.length != 2 || !_nipId.hasMatch(nip[1])) {
      return 'invalid: supported_nip debe ser un id de NIP '
          '(NIP-82)';
    }
    if (!nips.add(nip[1])) {
      return 'invalid: supported_nip repetido (NIP-82)';
    }
  }
  final commit = _single(
    event,
    'commit',
    requiredValue: false,
    description: 'commit',
  );
  if (commit.reason != null) return commit.reason;
  if (commit.value != null && !_commit.hasMatch(commit.value!)) {
    return 'invalid: commit del asset debe ser hex de 40 o '
        '64 (NIP-82)';
  }
  final isAndroid = platforms.any((f) => f.startsWith('android-'));
  if (isAndroid && _tags(event, 'version_code').isEmpty) {
    return 'invalid: asset Android exige version_code (NIP-82)';
  }
  final hashes = <String>{};
  for (final hash in _tags(event, 'apk_certificate_hash')) {
    if (hash.length != 2 || !_hex64.hasMatch(hash[1])) {
      return 'invalid: apk_certificate_hash debe ser el '
          'SHA-256 hex64 del certificado (NIP-82)';
    }
    if (!hashes.add(hash[1])) {
      return 'invalid: apk_certificate_hash repetido (NIP-82)';
    }
  }
  if (m.value == 'application/vnd.android.package-archive' && hashes.isEmpty) {
    return 'invalid: asset APK exige apk_certificate_hash '
        '(NIP-82)';
  }
  return null;
}

String? _invalidCuration(Event event) {
  final d = _single(event, 'd', requiredValue: true, description: 'id del set');
  if (d.reason != null) return d.reason;
  for (final name in ['title', 'description']) {
    final tag = _single(
      event,
      name,
      requiredValue: false,
      description: 'metadata',
    );
    if (tag.reason != null) return tag.reason;
  }
  final image = _single(
    event,
    'image',
    requiredValue: false,
    description: 'imagen',
  );
  if (image.reason != null) return image.reason;
  if (image.value != null && !_urlWithHost(image.value!, {'http', 'https'})) {
    return 'invalid: tag image del set debe ser URL http(s) '
        '(NIP-82)';
  }
  final fReason = _invalidPlatforms(event, exactlyOne: true);
  if (fReason != null) return fReason;
  final apps = <String>{};
  for (final a in _tags(event, 'a')) {
    if (a.length < 2 || !_validHint(a)) {
      return 'invalid: tag a del set sin coordenada o con '
          'relay hint que no es ws(s) (NIP-82)';
    }
    final coord = _coordinate(a[1]);
    if (coord == null || coord.kind != 32267 || coord.d.isEmpty) {
      return 'invalid: el set solo admite a a fichas '
          '32267:<pubkey>:<app-id> (NIP-82)';
    }
    if (!apps.add(a[1])) {
      return 'invalid: app a repetida en el set (NIP-82)';
    }
  }
  return null;
}

String? _invalidProof(Event event) {
  final d = _single(
    event,
    'd',
    requiredValue: true,
    description: 'certificado',
  );
  if (d.reason != null) return d.reason;
  if (!_hex64.hasMatch(d.value!)) {
    return 'invalid: d de la prueba debe ser el SHA-256 '
        'hex64 del certificado DER (NIP-82)';
  }
  final signature = _single(
    event,
    'signature',
    requiredValue: true,
    description: 'firma',
  );
  if (signature.reason != null) return signature.reason;
  try {
    if (base64Decode(signature.value!).isEmpty) {
      return 'invalid: signature de la prueba vacía (NIP-82)';
    }
  } catch (_) {
    return 'invalid: signature de la prueba no es base64 '
        '(NIP-82)';
  }
  final expiry = _single(
    event,
    'expiry',
    requiredValue: true,
    description: 'vencimiento',
  );
  if (expiry.reason != null) return expiry.reason;
  final expiryValue = int.tryParse(expiry.value!);
  if (expiryValue == null || expiryValue <= event.createdAt) {
    return 'invalid: expiry de la prueba debe ser un unix '
        'posterior al created_at (NIP-82)';
  }
  final revoked = _tags(event, 'revoked');
  if (revoked.length > 1 ||
      (revoked.isNotEmpty && revoked.single.length != 2)) {
    return 'invalid: tag revoked debe ser único '
        '["revoked", <motivo>] (NIP-82)';
  }
  return null;
}

String? _invalidCatalog(Event event) {
  // Private entries encrypted in content (NIP-51); plain
  // text ones do not get in, as in lists.dart.
  final contentValue = event.content.trim();
  if (contentValue.startsWith('[') || contentValue.startsWith('{')) {
    try {
      boundedJsonDecode(contentValue);
      return 'invalid: relays privados del catálogo en texto '
          'plano, deben ir cifrados (NIP-82)';
    } catch (_) {
      // Not JSON: it is ciphertext, none of the relay's business.
    }
  }
  final relays = <String>{};
  for (final r in _tags(event, 'r')) {
    if (r.length < 2 ||
        r.length > 3 ||
        !_urlWithHost(r[1], {'ws', 'wss'}) ||
        (r.length == 3 && !{'read', 'write'}.contains(r[2]))) {
      return 'invalid: tag r del catálogo debe ser '
          '["r", <url ws(s)>, read|write opcional] (NIP-82)';
    }
    if (!relays.add(r[1])) {
      return 'invalid: relay r repetido en el catálogo '
          '(NIP-82)';
    }
  }
  return null;
}

/// Null when the event is not a software event
/// (kinds 32267, 30063, 3063, 30267, 30509 and 10067) or
/// when it is well formed under NIP-82; otherwise the
/// rejection reason.
String? invalidSoftwareReason(Event event) {
  switch (event.kind) {
    case 32267:
      return _invalidListing(event);
    case 30063:
      return _invalidRelease(event);
    case 3063:
      return _invalidAsset(event);
    case 30267:
      return _invalidCuration(event);
    case 30509:
      return _invalidProof(event);
    case 10067:
      return _invalidCatalog(event);
    default:
      return null;
  }
}
