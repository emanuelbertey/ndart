/// NIP-F4 podcasts, parte relay: cada podcast es su propio
/// par de claves y publica su metadata reemplazable kind
/// 10154 (`title`/`image`/`description`, `website` repetible
/// y `p` de autores con rol host/cohost/editor), sus
/// episodios kind 54 (`title`, `image`/`description`
/// opcionales y al menos un `audio` con media type opcional,
/// repetible para variantes) y las listas 10064 (podcasts
/// que el autor dice authored) y 10054 (favoritos, ítems
/// `p`/`url` de NIP-51). Que el `p` de 10154 sea autor de
/// verdad lo confirma el cliente cruzando el 10064 del
/// autor, como pide la spec: el relay no lo puede saber y
/// no descarga ni el audio ni la imagen. Acá solo se valida
/// la forma; el reemplazo de 10154/10064/10054 por autor y
/// los filtros `#p` ya los resuelve NIP-01/SQLite.
///
/// NIP-F4 podcasts, relay side: each podcast is its own
/// key pair and publishes its replaceable kind 10154
/// metadata (`title`/`image`/`description`, repeatable
/// `website`, and author `p` tags with a host/cohost/editor
/// role), its kind 54 episodes (`title`, optional
/// `image`/`description`, and at least one `audio` tag with
/// an optional media type, repeatable for variants), and
/// the 10064 list (podcasts the author claims to have
/// authored) and 10054 list (favorites, `p`/`url` items
/// from NIP-51). Whether a 10154 `p` tag is really an
/// author is confirmed by the client by cross-checking the
/// author's 10064, as the spec asks: the relay cannot know
/// that, and it downloads neither the audio nor the image.
/// Only the shape is validated here; replacement of
/// 10154/10064/10054 per author and `#p` filters are
/// already handled by NIP-01/SQLite.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
// Media type de audio: audio/<subtipo> con parámetros opcionales
// (p. ej. audio/mpeg, audio/ogg; codecs=opus).
// Audio media type: an audio subtype with optional parameters
// (e.g. audio/mpeg, audio/ogg; codecs=opus).
final _mediaAudio = RegExp(r'^audio/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*'
    r'(\s*;\s*[A-Za-z0-9-]+=[^;\s]+)*$');
const _roles = {'host', 'cohost', 'editor'};

bool _urlWebValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      !valor.contains(RegExp(r'\s'));
}

/// null si no es podcast/episodio/lista F4 o si está bien
/// formado; motivo de rechazo si no.
///
/// Returns null when [evento] is not an F4 podcast, episode
/// or list kind, or when it is well formed; otherwise
/// returns the rejection reason.
String? motivoPodcastInvalido(Evento evento) {
  if (!const {54, 10054, 10064, 10154}.contains(evento.kind)) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-F4)';

  // Tag único no vacío; [url] exige además URL http(s) con host.
  // A single non-empty tag; [url] also requires an http(s)
  // URL with a host.
  String? unico(String nombre, {required bool requerido, bool url = false}) {
    final encontrados = tags(nombre);
    if (encontrados.isEmpty) {
      return requerido
          ? invalido('kind ${evento.kind} exige tag $nombre')
          : null;
    }
    if (encontrados.length > 1 ||
        encontrados.single.length != 2 ||
        encontrados.single[1].trim().isEmpty) {
      return invalido(
          'tag $nombre debe ser único y no vacío en kind ${evento.kind}');
    }
    if (url && !_urlWebValida(encontrados.single[1])) {
      return invalido('tag $nombre no es URL http(s) en '
          'kind ${evento.kind}');
    }
    return null;
  }

  if (evento.kind == 10154) {
    // Metadata del podcast: content vacío, todo va en tags.
    // Podcast metadata: empty content, everything is in tags.
    if (evento.content.isNotEmpty) {
      return invalido('metadata 10154 lleva content vacío');
    }
    for (final nombre in ['title', 'image', 'description']) {
      final motivo = unico(nombre, requerido: true, url: nombre == 'image');
      if (motivo != null) return motivo;
    }
    final sitios = <String>{};
    for (final tag in tags('website')) {
      if (tag.length != 2 || !_urlWebValida(tag[1])) {
        return invalido('website de 10154 debe ser URL http(s)');
      }
      if (!sitios.add(tag[1])) {
        return invalido('website repetido en 10154');
      }
    }
    final autores = <String>{};
    for (final tag in tags('p')) {
      if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
        return invalido('p de 10154 debe ser pubkey hex64 '
            'con rol opcional');
      }
      if (tag.length == 3 && !_roles.contains(tag[2])) {
        return invalido('rol de autor en 10154 debe ser '
            'host, cohost o editor');
      }
      if (!autores.add(tag[1])) {
        return invalido('autor p repetido en 10154');
      }
    }
    return null;
  }

  if (evento.kind == 54) {
    // Episodio: content es el markdown, puede ir vacío.
    // Episode: the content is the markdown, and may be empty.
    var motivo = unico('title', requerido: true);
    if (motivo != null) return motivo;
    motivo = unico('image', requerido: false, url: true);
    if (motivo != null) return motivo;
    motivo = unico('description', requerido: false);
    if (motivo != null) return motivo;
    final audios = tags('audio');
    if (audios.isEmpty) {
      return invalido('episodio 54 sin tag audio');
    }
    final urls = <String>{};
    for (final tag in audios) {
      if (tag.length < 2 || tag.length > 3 || !_urlWebValida(tag[1])) {
        return invalido('audio de 54 debe ser URL http(s) '
            'con media type opcional');
      }
      if (tag.length == 3 && !_mediaAudio.hasMatch(tag[2])) {
        return invalido('media type de audio en 54 debe ser '
            'audio/<subtipo>');
      }
      if (!urls.add(tag[1])) {
        return invalido('audio repetido en episodio 54');
      }
    }
    return null;
  }

  // 10064 authored / 10054 favoritos: la forma de ítem ya la
  // valida NIP-51 (lib/listas.dart); acá se cierra lo propio
  // de F4: sin ítems repetidos y, en 10064, solo `p` de
  // podcasts (un `url` ahí es favorito, no authored).
  // 10064 authored / 10054 favorites: the item shape is
  // already validated by NIP-51 (lib/listas.dart); what is
  // specific to F4 is closed here: no repeated items and,
  // in 10064, only podcast `p` items (a `url` there is a
  // favorite, not authored).
  final vistos = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || (tag[0] != 'p' && tag[0] != 'url')) continue;
    if (evento.kind == 10064 && tag[0] == 'url') {
      return invalido('lista authored 10064 solo lleva ítems p');
    }
    if (tag.length < 2 || tag[1].isEmpty) {
      return invalido('ítem ${tag[0]} sin valor en kind ${evento.kind}');
    }
    if (tag[0] == 'p' && !_hex64.hasMatch(tag[1])) {
      return invalido('ítem p no es hex64 en kind ${evento.kind}');
    }
    if (tag[0] == 'url' && !_urlWebValida(tag[1])) {
      return invalido('ítem url no es URL http(s) en 10054');
    }
    if (!vistos.add('${tag[0]}:${tag[1]}')) {
      return invalido('ítem ${tag[0]} repetido en kind ${evento.kind}');
    }
  }
  return null;
}
