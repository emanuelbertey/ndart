/// NIP-39 identidades en otras plataformas, parte relay: kind
/// 10011 reemplazable (una lista por autor; el reemplazo ya lo
/// resuelve NIP-01/SQLite) con tags `i` de la forma
/// `["i", "<plataforma>:<identidad>", "<prueba>", ...]`. La
/// prueba apunta a un post/gist/mensaje en la otra plataforma
/// con el texto de verificación y el npub del autor; verificarla
/// es del cliente (el relay no sale a buscarla), acá solo se
/// valida la forma para que un reclamo roto no se guarde ni pise
/// la lista válida anterior.
///
/// Plataformas de la spec con su forma de identidad/prueba:
/// `github` usuario + id de gist hex, `twitter` usuario + id de
/// tweet numérico, `mastodon` `instancia/@usuario` (con puerto
/// opcional) + id de post numérico, `telegram` id de usuario
/// numérico + `<canal>/<mensaje>`, `bluesky` handle tipo dominio
/// + record key, `discord` usuario + `<guild>/<canal>/<mensaje>`
/// numéricos. Plataforma desconocida pasa con forma genérica
/// (nombre `a-z0-9._-/` sin `:`, identidad y prueba sin espacios):
/// la spec deja la puerta abierta a claim types nuevos. Valores
/// extra en el tag `i` se aceptan (extensibilidad futura).
/// Sin tags `i` vale: es así como se retiran los reclamos.
/// `content` debe ir vacío, los reclamos van en tags.
///
/// El tag `i` en otros kinds es NIP-73 (ids de contenido
/// externo) y no se toca acá.
///
/// NIP-39 external identities, relay side: replaceable kind
/// 10011 (one list per author; replacement is already handled
/// by NIP-01/SQLite) with `i` tags of the form
/// `["i", "<platform>:<identity>", "<proof>", ...]`. The proof
/// points to a post/gist/message on the other platform holding
/// the verification text and the author's npub; checking it is
/// the client's job (the relay never fetches it), here only the
/// shape is validated so a broken claim is neither stored nor
/// overwrites the previous valid list.
///
/// Spec platforms and their identity/proof shapes: `github`
/// user + hex gist id, `twitter` user + numeric tweet id,
/// `mastodon` `instance/@user` (optional port) + numeric post
/// id, `telegram` numeric user id + `<channel>/<message>`,
/// `bluesky` domain-like handle + record key, `discord` user +
/// numeric `<guild>/<channel>/<message>`. An unknown platform
/// passes with a generic shape (name `a-z0-9._-/` without `:`,
/// identity and proof without spaces): the spec leaves the
/// door open to new claim types. Extra values in the `i` tag
/// are accepted (future extensibility). No `i` tags is valid:
/// that is how claims are withdrawn. `content` must be empty,
/// claims live in tags.
///
/// The `i` tag in other kinds is NIP-73 (external content ids)
/// and is not touched here.
library;

import 'evento.dart';

/// NIP-39 external identity claims list kind (replaceable).
const kindIdentidadesExternas = 10011;

final _plataforma = RegExp(r'^[a-z0-9._/-]+$');
final _sinEspacios = RegExp(r'^\S+$');
final _digitos = RegExp(r'^\d+$');
final _hex = RegExp(r'^[0-9a-fA-F]+$');
// Usuario GitHub: alfanumérico y guiones simples, sin empezar ni
// terminar en guión, hasta 39 caracteres.
final _usuarioGithub =
    RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$');
final _usuarioTwitter = RegExp(r'^[A-Za-z0-9_]{1,15}$');
// instancia[:puerto]/@usuario de Mastodon.
final _identidadMastodon = RegExp(
    r'^([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+)(?::(\d{1,5}))?/@([A-Za-z0-9_][A-Za-z0-9_.-]*)$');
// Handle Bluesky: dominio con al menos un punto.
final _handleBluesky = RegExp(
    r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$');
final _recordKey = RegExp(r'^[A-Za-z0-9._~-]+$');
final _canalTelegram = RegExp(r'^[A-Za-z0-9_]{5,32}$');
// Usuario Discord actual (minúsculas, dígitos, _ y .) o el viejo
// nombre#discriminador de 4 dígitos.
final _usuarioDiscord = RegExp(r'^(?:[a-z0-9_.]{2,32}|[^\s#]{2,32}#\d{4})$');

String _invalido(String detalle) => 'invalid: $detalle (NIP-39)';

/// Forma identidad/prueba según plataforma; null si está bien.
///
/// Identity/proof shape per platform; null when it is fine.
String? _motivoReclamo(String plataforma, String identidad, String prueba) {
  switch (plataforma) {
    case 'github':
      if (!_usuarioGithub.hasMatch(identidad)) {
        return _invalido('identidad github no es un usuario válido');
      }
      if (!_hex.hasMatch(prueba) || prueba.length > 64) {
        return _invalido('prueba github debe ser el id hex de un gist');
      }
    case 'twitter':
      if (!_usuarioTwitter.hasMatch(identidad)) {
        return _invalido('identidad twitter no es un usuario válido');
      }
      if (!_digitos.hasMatch(prueba)) {
        return _invalido('prueba twitter debe ser el id numérico de un tweet');
      }
    case 'mastodon':
      final m = _identidadMastodon.firstMatch(identidad);
      final puerto = m?.group(2) == null ? null : int.parse(m!.group(2)!);
      if (m == null || (puerto != null && (puerto < 1 || puerto > 65535))) {
        return _invalido('identidad mastodon debe ser instancia/@usuario');
      }
      if (!_digitos.hasMatch(prueba)) {
        return _invalido('prueba mastodon debe ser el id numérico de un post');
      }
    case 'telegram':
      if (!_digitos.hasMatch(identidad)) {
        return _invalido('identidad telegram debe ser el id numérico '
            'de usuario');
      }
      final partes = prueba.split('/');
      if (partes.length != 2 ||
          !_canalTelegram.hasMatch(partes[0]) ||
          !_digitos.hasMatch(partes[1])) {
        return _invalido('prueba telegram debe ser <canal>/<id de mensaje>');
      }
    case 'bluesky':
      if (!_handleBluesky.hasMatch(identidad)) {
        return _invalido('identidad bluesky debe ser un handle tipo '
            'dominio, sin @');
      }
      if (!_recordKey.hasMatch(prueba)) {
        return _invalido('prueba bluesky debe ser la record key de un post');
      }
    case 'discord':
      if (!_usuarioDiscord.hasMatch(identidad)) {
        return _invalido('identidad discord no es un usuario válido');
      }
      final partes = prueba.split('/');
      if (partes.length != 3 || partes.any((p) => !_digitos.hasMatch(p))) {
        return _invalido('prueba discord debe ser '
            '<guild>/<canal>/<mensaje> numéricos');
      }
    default:
      if (!_sinEspacios.hasMatch(identidad) || !_sinEspacios.hasMatch(prueba)) {
        return _invalido('identidad y prueba de $plataforma sin espacios');
      }
  }
  return null;
}

/// null si no es kind 10011 o si está bien formado; motivo de
/// rechazo si no.
///
/// Null when it is not kind 10011 or when it is well formed;
/// otherwise the rejection reason. `content` must be empty and
/// every `i` tag must be `"<platform>:<identity>"` plus a proof
/// shaped for that platform; the same claim twice (even with a
/// different proof or identity case) is invalid, while two
/// different identities on the same platform are fine.
String? motivoIdentidadesExternasInvalido(Evento evento) {
  if (evento.kind != kindIdentidadesExternas) return null;
  if (evento.content.isNotEmpty) {
    return _invalido('content de kind 10011 debe ir vacío, '
        'los reclamos van en tags i');
  }
  final vistos = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || tag[0] != 'i') continue;
    if (tag.length < 3) {
      return _invalido('tag i exige ["i", "<plataforma>:<identidad>", '
          '"<prueba>"]');
    }
    final corte = tag[1].indexOf(':');
    if (corte <= 0 || corte == tag[1].length - 1) {
      return _invalido('tag i debe ser <plataforma>:<identidad>');
    }
    final plataforma = tag[1].substring(0, corte);
    final identidad = tag[1].substring(corte + 1);
    if (!_plataforma.hasMatch(plataforma)) {
      return _invalido('plataforma "$plataforma" solo admite '
          'a-z, 0-9 y . _ - /');
    }
    final motivo = _motivoReclamo(plataforma, identidad, tag[2]);
    if (motivo != null) return motivo;
    // Mismo reclamo dos veces (aunque cambie la prueba o el caso
    // de la identidad) es forma inválida; dos identidades
    // distintas en la misma plataforma sí valen.
    if (!vistos.add('$plataforma:${identidad.toLowerCase()}')) {
      return _invalido('reclamo $plataforma:$identidad repetido');
    }
  }
  return null;
}
