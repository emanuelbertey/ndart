/// NIP-C0, parte relay: fragmentos de código kind 1337.
/// El `content` es el código y los tags opcionales de la
/// spec describen el fragmento: `l` lenguaje en minúscula
/// (acá `l` es el lenguaje, no una etiqueta NIP-32; esa
/// exención vive en etiqueta.dart), `name` nombre de
/// archivo, `extension` sin punto, `description`,
/// `runtime`, `license` SPDX repetible (multi-licencia,
/// con referencia opcional al texto), `dep` repetible y
/// `repo` URL estándar o coordenada de un anuncio de
/// repositorio NIP-34 (`30617:<pubkey>:<d>`, con hint de
/// relay ws(s) opcional).
///
/// El relay valida forma, guarda y difunde; resaltar la
/// sintaxis, copiar o ejecutar el fragmento es del
/// cliente. Tags desconocidos pasan (p. ej. `t` de tema,
/// que valida perfil.dart como en cualquier kind).
///
/// NIP-C0, relay side: kind 1337 code snippets. The
/// `content` is the code itself, and the optional tags
/// from the spec describe the snippet: `l` for the
/// lowercase language (here `l` means language, not a
/// NIP-32 label; that exemption lives in etiqueta.dart),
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
/// example a `t` topic tag, which perfil.dart validates
/// as it does for any kind).
library;

import 'evento.dart';

final _control = RegExp(r'[\x00-\x1f\x7f]');
final _lenguaje = RegExp(r'^[a-z0-9][a-z0-9+#._-]*$');
final _extension = RegExp(r'^[A-Za-z0-9][A-Za-z0-9+_-]*$');
final _spdx = RegExp(r'^[A-Za-z0-9][A-Za-z0-9.+-]*$');
final _coordRepo = RegExp(r'^30617:([0-9a-f]{64}):(.+)$', dotAll: true);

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

/// Tag único opcional `["nombre", valor]` no vacío;
/// devuelve el valor o null dejando el motivo en [motivo].
///
/// A single optional `["name", value]` tag with a
/// non-empty value; returns the value, or null with the
/// rejection reason in the `motivo` field.
({String? valor, String? motivo}) _unico(
  Evento evento,
  String nombre,
  String descripcion,
) {
  final tags = _tags(evento, nombre);
  if (tags.isEmpty) return (valor: null, motivo: null);
  if (tags.length > 1 ||
      tags.single.length != 2 ||
      tags.single[1].isEmpty ||
      _control.hasMatch(tags.single[1])) {
    return (
      valor: null,
      motivo: 'invalid: tag $nombre debe ser único y no vacío '
          '($descripcion) (NIP-C0)'
    );
  }
  return (valor: tags.single[1], motivo: null);
}

/// null si el evento está bien formado según NIP-C0.
///
/// Returns null when [evento] is a well-formed NIP-C0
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
String? motivoCodigoInvalido(Evento evento) {
  if (evento.kind != 1337) return null;
  if (evento.content.trim().isEmpty) {
    return 'invalid: kind 1337 sin código en content (NIP-C0)';
  }

  final lenguaje = _unico(evento, 'l', 'lenguaje');
  if (lenguaje.motivo != null) return lenguaje.motivo;
  if (lenguaje.valor != null && !_lenguaje.hasMatch(lenguaje.valor!)) {
    return 'invalid: tag l debe ser el lenguaje en minúscula, '
        'sin espacios (NIP-C0)';
  }

  final nombre = _unico(evento, 'name', 'nombre de archivo');
  if (nombre.motivo != null) return nombre.motivo;
  if (nombre.valor != null &&
      (nombre.valor!.contains('/') || nombre.valor!.contains(r'\'))) {
    return 'invalid: tag name debe ser un nombre de archivo, '
        'sin ruta (NIP-C0)';
  }

  final extension = _unico(evento, 'extension', 'extensión');
  if (extension.motivo != null) return extension.motivo;
  if (extension.valor != null && !_extension.hasMatch(extension.valor!)) {
    return 'invalid: tag extension debe ir sin punto, solo '
        'letras y números (NIP-C0)';
  }

  for (final (tag, descripcion) in [
    ('description', 'descripción'),
    ('runtime', 'runtime'),
  ]) {
    final unico = _unico(evento, tag, descripcion);
    if (unico.motivo != null) return unico.motivo;
  }

  // Multi-licencia: cada license es un id SPDX corto, con
  // referencia opcional al texto de la licencia.
  // Multi-licensing: each license is a short SPDX
  // identifier, with an optional reference to the text.
  final licencias = <String>{};
  for (final t in _tags(evento, 'license')) {
    if (t.length < 2 || t.length > 3 || !_spdx.hasMatch(t[1])) {
      return 'invalid: tag license debe ser un id SPDX corto '
          '(NIP-C0)';
    }
    if (t.length == 3 && !_urlConHost(t[2], {'http', 'https'})) {
      return 'invalid: referencia de license debe ser URL '
          'http(s) (NIP-C0)';
    }
    if (!licencias.add(t[1])) {
      return 'invalid: tag license repetido ${t[1]} (NIP-C0)';
    }
  }

  final dependencias = <String>{};
  for (final t in _tags(evento, 'dep')) {
    if (t.length != 2 || t[1].isEmpty || _control.hasMatch(t[1])) {
      return 'invalid: tag dep debe ser ["dep", <dependencia>] '
          '(NIP-C0)';
    }
    if (!dependencias.add(t[1])) {
      return 'invalid: tag dep repetido (NIP-C0)';
    }
  }

  final repos = _tags(evento, 'repo');
  if (repos.length > 1) {
    return 'invalid: tag repo debe ser único (NIP-C0)';
  }
  if (repos.isNotEmpty) {
    final repo = repos.single;
    final valor = repo.length >= 2 ? repo[1] : '';
    if (_coordRepo.hasMatch(valor)) {
      // Coordenada NIP-34: el tercer elemento, si viene, es
      // el hint de relay donde encontrar el anuncio.
      // NIP-34 coordinate: the third element, when present,
      // is the relay hint where the announcement lives.
      if (repo.length > 3 ||
          (repo.length == 3 &&
              repo[2].isNotEmpty &&
              !_urlConHost(repo[2], {'ws', 'wss'}))) {
        return 'invalid: hint de repo debe ser URL ws(s) '
            '(NIP-C0)';
      }
    } else if (repo.length != 2 ||
        !_urlConHost(valor, {'http', 'https', 'git', 'ssh'})) {
      return 'invalid: tag repo debe ser URL estándar o '
          'coordenada 30617:<pubkey>:<d> (NIP-C0)';
    }
  }
  return null;
}
