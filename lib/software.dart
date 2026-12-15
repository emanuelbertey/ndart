/// NIP-82, parte relay: aplicaciones de software. La ficha
/// es el direccionable kind 32267 (`d` id de la app, `name`,
/// plataformas `f` del Apéndice A, `summary`/`icon`/`image`/
/// `t`/`url`/`repository`/`a` a un repo NIP-34/`license`
/// SPDX), el release es el direccionable kind 30063 (`i` id
/// de la app + `version` unidos en el `d` con `@`, canal
/// `c`, plataformas `f` y assets `e`), el asset es el kind
/// 3063 (`i`/`x` SHA-256/`version`/`m` MIME del Apéndice C/
/// `f`, `url`/`size` y demás opcionales; Android exige
/// `version_code` y un APK exige `apk_certificate_hash`),
/// el set de curaduría es el direccionable kind 30267
/// (NIP-51 con `f` de plataforma y `a` solo a fichas
/// 32267), la prueba de identidad es el direccionable
/// kind 30509 (`d` hash del certificado X.509, `signature`
/// base64, `expiry` posterior al evento, `revoked`
/// opcional) y el catálogo de relays es el reemplazable
/// kind 10067 (tags `r` ws(s) con marca `read`/`write`,
/// privados cifrados en `content` como en NIP-51).
///
/// El relay valida forma, guarda y difunde: verificar la
/// firma del certificado contra el APK, que el hash `x`
/// sea el del archivo descargado o que el release apunte a
/// assets reales es del cliente que instala. El `i` de
/// 30063/3063 es identificador de app, no contenido
/// externo NIP-73, y el `r` de 10067 es relay ws(s), no
/// URL web NIP-24 (esas exenciones viven en
/// contenido_externo.dart y perfil.dart). Tags
/// desconocidos pasan.
///
/// English: NIP-82, relay side: software applications. The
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
/// contenido_externo.dart and perfil.dart). Unknown tags
/// pass through.
library;

import 'dart:convert';

import 'evento.dart';
import 'limites.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _control = RegExp(r'[\x00-\x1f\x7f]');
final _espacios = RegExp(r'\s');
final _version = RegExp(r'^v?[0-9A-Za-z]+([.\-_+][0-9A-Za-z]+)*$');
final _canal = RegExp(r'^[a-z0-9][a-z0-9_-]*$');
final _enteroPositivo = RegExp(r'^[1-9][0-9]*$');
final _spdx = RegExp(r'^[A-Za-z0-9][A-Za-z0-9.+-]*$');
final _nipId = RegExp(r'^[0-9A-Za-z]{1,4}$');
final _commit = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');
final _scpGit = RegExp(r'^[^@\s]+@[^:\s]+:.+$');

/// Apéndice A: identificadores de plataforma.
const _plataformas = {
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

/// Apéndice C: MIME de asset instalable/ejecutable. Los
/// archivos genéricos (zip/gzip) y paquetes con
/// dependencias (.deb/.rpm) quedan fuera de la spec.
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

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

bool _urlConHost(String valor, Set<String> esquemas) {
  if (_control.hasMatch(valor) || valor.contains(' ')) return false;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      esquemas.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Hint de relay en la posición 2 de un tag `a`/`e`:
/// ausente o vacío vale, si viene es URL ws(s).
bool _hintValido(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || _urlConHost(tag[2], {'ws', 'wss'});

/// Tag único `["nombre", valor]` no vacío; devuelve el
/// valor o null dejando el motivo en [motivo].
({String? valor, String? motivo}) _unico(
  Evento evento,
  String nombre, {
  required bool requerido,
  required String descripcion,
}) {
  final tags = _tags(evento, nombre);
  if (tags.isEmpty) {
    return requerido
        ? (
            valor: null,
            motivo: 'invalid: kind ${evento.kind} exige un tag '
                '$nombre ($descripcion) (NIP-82)'
          )
        : (valor: null, motivo: null);
  }
  if (tags.length > 1 ||
      tags.single.length != 2 ||
      tags.single[1].isEmpty ||
      _control.hasMatch(tags.single[1])) {
    return (
      valor: null,
      motivo: 'invalid: tag $nombre debe ser único y no vacío '
          '($descripcion) (NIP-82)'
    );
  }
  return (valor: tags.single[1], motivo: null);
}

/// Id de app: cualquier string según la spec (reverse
/// domain recomendado), pero sin espacios ni `@` para que
/// el `d` del release (`<app-id>@<version>`) se pueda
/// partir sin ambigüedad.
bool _idAppValido(String valor) =>
    valor.isNotEmpty &&
    !valor.contains('@') &&
    !_espacios.hasMatch(valor) &&
    !_control.hasMatch(valor);

/// Plataformas `f`: al menos una (o exactamente una si
/// [exactamenteUna]), del Apéndice A y sin repetir.
String? _plataformasInvalidas(Evento evento, {bool exactamenteUna = false}) {
  final fs = _tags(evento, 'f');
  if (fs.isEmpty || (exactamenteUna && fs.length != 1)) {
    return 'invalid: kind ${evento.kind} exige '
        '${exactamenteUna ? 'un solo' : 'al menos un'} tag f '
        'de plataforma (NIP-82)';
  }
  final vistas = <String>{};
  for (final f in fs) {
    if (f.length != 2 || !_plataformas.contains(f[1])) {
      return 'invalid: plataforma f "${f.length > 1 ? f[1] : ''}" '
          'no es del Apéndice A (NIP-82)';
    }
    if (!vistas.add(f[1])) {
      return 'invalid: plataforma f repetida ${f[1]} (NIP-82)';
    }
  }
  return null;
}

/// Coordenada `kind:pubkey:d` ya partida; el `d` puede
/// traer `:` adentro. null si no tiene esa forma.
({int kind, String pubkey, String d})? _coordenada(String valor) {
  final i1 = valor.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = valor.indexOf(':', i1 + 1);
  if (i2 < 0) return null;
  final kind = int.tryParse(valor.substring(0, i1));
  if (kind == null || kind < 0 || kind > 65535) return null;
  final pubkey = valor.substring(i1 + 1, i2);
  if (!_hex64.hasMatch(pubkey)) return null;
  return (kind: kind, pubkey: pubkey, d: valor.substring(i2 + 1));
}

String? _fichaInvalida(Evento evento) {
  final d = _unico(evento, 'd', requerido: true, descripcion: 'id de la app');
  if (d.motivo != null) return d.motivo;
  if (!_idAppValido(d.valor!)) {
    return 'invalid: d de la ficha debe ser el id de la app, '
        'sin espacios ni @ (NIP-82)';
  }
  final name = _unico(evento, 'name', requerido: true, descripcion: 'nombre');
  if (name.motivo != null) return name.motivo;
  final motivoF = _plataformasInvalidas(evento);
  if (motivoF != null) return motivoF;
  final summary =
      _unico(evento, 'summary', requerido: false, descripcion: 'resumen');
  if (summary.motivo != null) return summary.motivo;
  final icon = _unico(evento, 'icon', requerido: false, descripcion: 'icono');
  if (icon.motivo != null) return icon.motivo;
  if (icon.valor != null && !_urlConHost(icon.valor!, {'http', 'https'})) {
    return 'invalid: tag icon debe ser URL http(s) (NIP-82)';
  }
  final imagenes = <String>{};
  for (final imagen in _tags(evento, 'image')) {
    if (imagen.length != 2 || !_urlConHost(imagen[1], {'http', 'https'})) {
      return 'invalid: tag image debe ser '
          '["image", <url http(s)>] (NIP-82)';
    }
    if (!imagenes.add(imagen[1])) {
      return 'invalid: tag image repetido (NIP-82)';
    }
  }
  final url = _unico(evento, 'url', requerido: false, descripcion: 'web');
  if (url.motivo != null) return url.motivo;
  if (url.valor != null && !_urlConHost(url.valor!, {'http', 'https'})) {
    return 'invalid: tag url debe ser URL http(s) (NIP-82)';
  }
  final repo = _unico(evento, 'repository',
      requerido: false, descripcion: 'repo clonable');
  if (repo.motivo != null) return repo.motivo;
  if (repo.valor != null &&
      !_urlConHost(repo.valor!, {'https', 'git', 'ssh'}) &&
      !_scpGit.hasMatch(repo.valor!)) {
    return 'invalid: tag repository debe ser una URL que '
        'git clone acepte (https/git/ssh o git@host:path) '
        '(NIP-82)';
  }
  // Puntero opcional al repo NIP-34: solo coordenadas 30617.
  final repos = <String>{};
  for (final a in _tags(evento, 'a')) {
    if (a.length < 2 || !_hintValido(a)) {
      return 'invalid: tag a de la ficha sin coordenada o con '
          'relay hint que no es ws(s) (NIP-82)';
    }
    final coord = _coordenada(a[1]);
    if (coord == null || coord.kind != 30617 || coord.d.isEmpty) {
      return 'invalid: tag a de la ficha solo apunta a un repo '
          '30617:<pubkey>:<repo-id> (NIP-82)';
    }
    if (!repos.add(a[1])) {
      return 'invalid: tag a de repo repetido (NIP-82)';
    }
  }
  final license =
      _unico(evento, 'license', requerido: false, descripcion: 'SPDX');
  if (license.motivo != null) return license.motivo;
  if (license.valor != null && !_spdx.hasMatch(license.valor!)) {
    return 'invalid: tag license debe ser un id SPDX (NIP-82)';
  }
  return null;
}

String? _releaseInvalido(Evento evento) {
  final i = _unico(evento, 'i', requerido: true, descripcion: 'id de la app');
  if (i.motivo != null) return i.motivo;
  if (!_idAppValido(i.valor!)) {
    return 'invalid: i del release debe ser el id de la app, '
        'sin espacios ni @ (NIP-82)';
  }
  final version =
      _unico(evento, 'version', requerido: true, descripcion: 'versión');
  if (version.motivo != null) return version.motivo;
  if (!_version.hasMatch(version.valor!)) {
    return 'invalid: version del release mal formada (NIP-82)';
  }
  final d = _unico(evento, 'd', requerido: true, descripcion: 'app@versión');
  if (d.motivo != null) return d.motivo;
  if (d.valor != '${i.valor}@${version.valor}') {
    return 'invalid: d del release debe ser '
        '<app-id>@<version> de sus tags i/version (NIP-82)';
  }
  final c = _unico(evento, 'c', requerido: true, descripcion: 'canal');
  if (c.motivo != null) return c.motivo;
  if (!_canal.hasMatch(c.valor!)) {
    return 'invalid: canal c debe ser main/beta/nightly/dev '
        'o un id custom en minúsculas (NIP-82)';
  }
  final motivoF = _plataformasInvalidas(evento);
  if (motivoF != null) return motivoF;
  final assets = <String>{};
  for (final e in _tags(evento, 'e')) {
    if (e.length < 2 || !_hex64.hasMatch(e[1]) || !_hintValido(e)) {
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

String? _assetInvalido(Evento evento) {
  final i = _unico(evento, 'i', requerido: true, descripcion: 'id de la app');
  if (i.motivo != null) return i.motivo;
  if (!_idAppValido(i.valor!)) {
    return 'invalid: i del asset debe ser el id de la app, '
        'sin espacios ni @ (NIP-82)';
  }
  final x = _unico(evento, 'x', requerido: true, descripcion: 'SHA-256');
  if (x.motivo != null) return x.motivo;
  if (!_hex64.hasMatch(x.valor!)) {
    return 'invalid: x del asset debe ser el SHA-256 hex64 '
        'del archivo (NIP-82)';
  }
  final version =
      _unico(evento, 'version', requerido: true, descripcion: 'versión');
  if (version.motivo != null) return version.motivo;
  if (!_version.hasMatch(version.valor!)) {
    return 'invalid: version del asset mal formada (NIP-82)';
  }
  final m = _unico(evento, 'm', requerido: true, descripcion: 'MIME');
  if (m.motivo != null) return m.motivo;
  if (!_mimes.contains(m.valor)) {
    return 'invalid: m del asset no es un MIME instalable '
        'del Apéndice C (NIP-82)';
  }
  final motivoF = _plataformasInvalidas(evento);
  if (motivoF != null) return motivoF;
  final plataformas = [for (final f in _tags(evento, 'f')) f[1]];
  final urls = <String>{};
  for (final url in _tags(evento, 'url')) {
    if (url.length != 2 || !_urlConHost(url[1], {'http', 'https'})) {
      return 'invalid: tag url del asset debe ser '
          '["url", <url http(s)>] (NIP-82)';
    }
    if (!urls.add(url[1])) {
      return 'invalid: tag url del asset repetido (NIP-82)';
    }
  }
  for (final nombre in [
    'size',
    'version_code',
    'min_allowed_version_code',
  ]) {
    final tag = _unico(evento, nombre,
        requerido: false, descripcion: 'entero positivo');
    if (tag.motivo != null) return tag.motivo;
    if (tag.valor != null && !_enteroPositivo.hasMatch(tag.valor!)) {
      return 'invalid: tag $nombre del asset debe ser un '
          'entero positivo (NIP-82)';
    }
  }
  for (final nombre in [
    'min_platform_version',
    'target_platform_version',
    'variant',
    'filename',
    'min_allowed_version',
  ]) {
    final tag =
        _unico(evento, nombre, requerido: false, descripcion: 'opcional');
    if (tag.motivo != null) return tag.motivo;
    if (tag.valor != null &&
        (nombre == 'filename' && tag.valor!.contains('/'))) {
      return 'invalid: filename del asset es el nombre '
          'original, sin ruta (NIP-82)';
    }
    if (tag.valor != null &&
        nombre == 'min_allowed_version' &&
        !_version.hasMatch(tag.valor!)) {
      return 'invalid: min_allowed_version mal formada (NIP-82)';
    }
  }
  final nips = <String>{};
  for (final nip in _tags(evento, 'supported_nip')) {
    if (nip.length != 2 || !_nipId.hasMatch(nip[1])) {
      return 'invalid: supported_nip debe ser un id de NIP '
          '(NIP-82)';
    }
    if (!nips.add(nip[1])) {
      return 'invalid: supported_nip repetido (NIP-82)';
    }
  }
  final commit =
      _unico(evento, 'commit', requerido: false, descripcion: 'commit');
  if (commit.motivo != null) return commit.motivo;
  if (commit.valor != null && !_commit.hasMatch(commit.valor!)) {
    return 'invalid: commit del asset debe ser hex de 40 o '
        '64 (NIP-82)';
  }
  final esAndroid = plataformas.any((f) => f.startsWith('android-'));
  if (esAndroid && _tags(evento, 'version_code').isEmpty) {
    return 'invalid: asset Android exige version_code (NIP-82)';
  }
  final hashes = <String>{};
  for (final hash in _tags(evento, 'apk_certificate_hash')) {
    if (hash.length != 2 || !_hex64.hasMatch(hash[1])) {
      return 'invalid: apk_certificate_hash debe ser el '
          'SHA-256 hex64 del certificado (NIP-82)';
    }
    if (!hashes.add(hash[1])) {
      return 'invalid: apk_certificate_hash repetido (NIP-82)';
    }
  }
  if (m.valor == 'application/vnd.android.package-archive' && hashes.isEmpty) {
    return 'invalid: asset APK exige apk_certificate_hash '
        '(NIP-82)';
  }
  return null;
}

String? _curaduriaInvalida(Evento evento) {
  final d = _unico(evento, 'd', requerido: true, descripcion: 'id del set');
  if (d.motivo != null) return d.motivo;
  for (final nombre in ['title', 'description']) {
    final tag =
        _unico(evento, nombre, requerido: false, descripcion: 'metadata');
    if (tag.motivo != null) return tag.motivo;
  }
  final image =
      _unico(evento, 'image', requerido: false, descripcion: 'imagen');
  if (image.motivo != null) return image.motivo;
  if (image.valor != null && !_urlConHost(image.valor!, {'http', 'https'})) {
    return 'invalid: tag image del set debe ser URL http(s) '
        '(NIP-82)';
  }
  final motivoF = _plataformasInvalidas(evento, exactamenteUna: true);
  if (motivoF != null) return motivoF;
  final apps = <String>{};
  for (final a in _tags(evento, 'a')) {
    if (a.length < 2 || !_hintValido(a)) {
      return 'invalid: tag a del set sin coordenada o con '
          'relay hint que no es ws(s) (NIP-82)';
    }
    final coord = _coordenada(a[1]);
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

String? _pruebaInvalida(Evento evento) {
  final d = _unico(evento, 'd', requerido: true, descripcion: 'certificado');
  if (d.motivo != null) return d.motivo;
  if (!_hex64.hasMatch(d.valor!)) {
    return 'invalid: d de la prueba debe ser el SHA-256 '
        'hex64 del certificado DER (NIP-82)';
  }
  final firma =
      _unico(evento, 'signature', requerido: true, descripcion: 'firma');
  if (firma.motivo != null) return firma.motivo;
  try {
    if (base64Decode(firma.valor!).isEmpty) {
      return 'invalid: signature de la prueba vacía (NIP-82)';
    }
  } catch (_) {
    return 'invalid: signature de la prueba no es base64 '
        '(NIP-82)';
  }
  final expiry =
      _unico(evento, 'expiry', requerido: true, descripcion: 'vencimiento');
  if (expiry.motivo != null) return expiry.motivo;
  final vence = int.tryParse(expiry.valor!);
  if (vence == null || vence <= evento.createdAt) {
    return 'invalid: expiry de la prueba debe ser un unix '
        'posterior al created_at (NIP-82)';
  }
  final revocados = _tags(evento, 'revoked');
  if (revocados.length > 1 ||
      (revocados.isNotEmpty && revocados.single.length != 2)) {
    return 'invalid: tag revoked debe ser único '
        '["revoked", <motivo>] (NIP-82)';
  }
  return null;
}

String? _catalogoInvalido(Evento evento) {
  // Privados cifrados en content (NIP-51); en texto plano
  // no entran, igual que en listas.dart.
  final contenido = evento.content.trim();
  if (contenido.startsWith('[') || contenido.startsWith('{')) {
    try {
      jsonDecodeAcotado(contenido);
      return 'invalid: relays privados del catálogo en texto '
          'plano, deben ir cifrados (NIP-82)';
    } catch (_) {
      // No es JSON: es ciphertext, no es asunto del relay.
    }
  }
  final relays = <String>{};
  for (final r in _tags(evento, 'r')) {
    if (r.length < 2 ||
        r.length > 3 ||
        !_urlConHost(r[1], {'ws', 'wss'}) ||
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

/// null si no es de software o si está bien formado según
/// NIP-82.
///
/// English: null when the event is not a software event
/// (kinds 32267, 30063, 3063, 30267, 30509 and 10067) or
/// when it is well formed under NIP-82; otherwise the
/// rejection reason.
String? motivoSoftwareInvalido(Evento evento) {
  switch (evento.kind) {
    case 32267:
      return _fichaInvalida(evento);
    case 30063:
      return _releaseInvalido(evento);
    case 3063:
      return _assetInvalido(evento);
    case 30267:
      return _curaduriaInvalida(evento);
    case 30509:
      return _pruebaInvalida(evento);
    case 10067:
      return _catalogoInvalido(evento);
    default:
      return null;
  }
}
