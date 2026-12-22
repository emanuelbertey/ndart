/// NIP-C0, relay side: kind 1337 code snippets. The
/// `content` is the code itself, and the optional tags
/// from the spec describe the snippet: `l` for the
/// lowercase language (here `l` means language, not a
/// NIP-32 label; that exemption lives in label.dart),
/// `name` for the file name, `extension` without the dot,
/// `description`, `runtime`, a repeatable SPDX `license`
/// (multi-licensing, with an optional reference to the
/// license text), a repeatable `dep`, and `repo` as a
/// standard URL or as a NIP-34 repository announcement
/// coordinate (`30617:<pubkey>:<d>`, with an optional
/// ws(s) relay hint).
///
/// The relay validates the shape, stores, and broadcasts;
/// syntax highlighting, copying, or running the snippet
/// is the client's job. Unknown tags pass through (for
/// example a `t` topic tag, which profile.dart validates
/// as it does for any kind).
library;

import 'event.dart';

final _control = RegExp(r'[\x00-\x1f\x7f]');
final _languagePattern = RegExp(r'^[a-z0-9][a-z0-9+#._-]*$');
final _extension = RegExp(r'^[A-Za-z0-9][A-Za-z0-9+_-]*$');
final _spdx = RegExp(r'^[A-Za-z0-9][A-Za-z0-9.+-]*$');
final _repoCoordinate = RegExp(r'^30617:([0-9a-f]{64}):(.+)$', dotAll: true);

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

/// A single optional `["name", value]` tag with a
/// non-empty value; returns the value, or null with the
/// rejection reason in the `reason` field.
({String? value, String? reason}) _single(
  Event event,
  String name,
  String description,
) {
  final tags = _tags(event, name);
  if (tags.isEmpty) return (value: null, reason: null);
  if (tags.length > 1 ||
      tags.single.length != 2 ||
      tags.single[1].isEmpty ||
      _control.hasMatch(tags.single[1])) {
    return (
      value: null,
      reason:
          'invalid: tag $name debe ser único y no vacío '
          '($description) (NIP-C0)',
    );
  }
  return (value: tags.single[1], reason: null);
}

/// Returns null when [event] is a well-formed NIP-C0
/// kind 1337 code snippet, or a human-readable rejection
/// reason otherwise. Events of any other kind return
/// null: this check only applies to kind 1337.
///
/// The snippet code goes in `content` and must not be
/// blank. The optional single tags `l` (lowercase
/// language), `name` (file name, no path), `extension`
/// (no dot), `description`, and `runtime` must each
/// appear at most once with a non-empty value. `license`
/// may repeat for multi-licensing, each value a short
/// SPDX identifier with an optional http(s) reference,
/// and `dep` may repeat once per dependency. `repo` is a
/// single standard URL, or a NIP-34 coordinate
/// `30617:<pubkey>:<d>` with an optional ws(s) relay hint.
String? invalidCodeReason(Event event) {
  if (event.kind != 1337) return null;
  if (event.content.trim().isEmpty) {
    return 'invalid: kind 1337 sin código en content (NIP-C0)';
  }

  final language = _single(event, 'l', 'lenguaje');
  if (language.reason != null) return language.reason;
  if (language.value != null && !_languagePattern.hasMatch(language.value!)) {
    return 'invalid: tag l debe ser el lenguaje en minúscula, '
        'sin espacios (NIP-C0)';
  }

  final name = _single(event, 'name', 'nombre de archivo');
  if (name.reason != null) return name.reason;
  if (name.value != null &&
      (name.value!.contains('/') || name.value!.contains(r'\'))) {
    return 'invalid: tag name debe ser un nombre de archivo, '
        'sin ruta (NIP-C0)';
  }

  final extension = _single(event, 'extension', 'extensión');
  if (extension.reason != null) return extension.reason;
  if (extension.value != null && !_extension.hasMatch(extension.value!)) {
    return 'invalid: tag extension debe ir sin punto, solo '
        'letras y números (NIP-C0)';
  }

  for (final (tag, description) in [
    ('description', 'descripción'),
    ('runtime', 'runtime'),
  ]) {
    final single = _single(event, tag, description);
    if (single.reason != null) return single.reason;
  }

  // Multi-licensing: each license is a short SPDX
  // identifier, with an optional reference to the text.
  final licenses = <String>{};
  for (final t in _tags(event, 'license')) {
    if (t.length < 2 || t.length > 3 || !_spdx.hasMatch(t[1])) {
      return 'invalid: tag license debe ser un id SPDX corto '
          '(NIP-C0)';
    }
    if (t.length == 3 && !_urlWithHost(t[2], {'http', 'https'})) {
      return 'invalid: referencia de license debe ser URL '
          'http(s) (NIP-C0)';
    }
    if (!licenses.add(t[1])) {
      return 'invalid: tag license repetido ${t[1]} (NIP-C0)';
    }
  }

  final dependencies = <String>{};
  for (final t in _tags(event, 'dep')) {
    if (t.length != 2 || t[1].isEmpty || _control.hasMatch(t[1])) {
      return 'invalid: tag dep debe ser ["dep", <dependencia>] '
          '(NIP-C0)';
    }
    if (!dependencies.add(t[1])) {
      return 'invalid: tag dep repetido (NIP-C0)';
    }
  }

  final repos = _tags(event, 'repo');
  if (repos.length > 1) {
    return 'invalid: tag repo debe ser único (NIP-C0)';
  }
  if (repos.isNotEmpty) {
    final repo = repos.single;
    final value = repo.length >= 2 ? repo[1] : '';
    if (_repoCoordinate.hasMatch(value)) {
      // NIP-34 coordinate: the third element, when present,
      // is the relay hint where the announcement lives.
      if (repo.length > 3 ||
          (repo.length == 3 &&
              repo[2].isNotEmpty &&
              !_urlWithHost(repo[2], {'ws', 'wss'}))) {
        return 'invalid: hint de repo debe ser URL ws(s) '
            '(NIP-C0)';
      }
    } else if (repo.length != 2 ||
        !_urlWithHost(value, {'http', 'https', 'git', 'ssh'})) {
      return 'invalid: tag repo debe ser URL estándar o '
          'coordenada 30617:<pubkey>:<d> (NIP-C0)';
    }
  }
  return null;
}
