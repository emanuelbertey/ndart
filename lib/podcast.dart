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

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
// Audio media type: an audio subtype with optional parameters
// (e.g. audio/mpeg, audio/ogg; codecs=opus).
final _mediaAudio = RegExp(
  r'^audio/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*'
  r'(\s*;\s*[A-Za-z0-9-]+=[^;\s]+)*$',
);
const _roles = {'host', 'cohost', 'editor'};

bool _validWebUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

/// Returns null when [event] is not an F4 podcast, episode
/// or list kind, or when it is well formed; otherwise
/// returns the rejection reason.
String? invalidPodcastReason(Event event) {
  if (!const {54, 10054, 10064, 10154}.contains(event.kind)) {
    return null;
  }
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-F4)';

  // A single non-empty tag; [url] also requires an http(s)
  // URL with a host.
  String? single(String name, {required bool required, bool url = false}) {
    final found = tags(name);
    if (found.isEmpty) {
      return required ? invalid('kind ${event.kind} exige tag $name') : null;
    }
    if (found.length > 1 ||
        found.single.length != 2 ||
        found.single[1].trim().isEmpty) {
      return invalid(
        'tag $name debe ser único y no vacío en kind ${event.kind}',
      );
    }
    if (url && !_validWebUrl(found.single[1])) {
      return invalid(
        'tag $name no es URL http(s) en '
        'kind ${event.kind}',
      );
    }
    return null;
  }

  if (event.kind == 10154) {
    // Podcast metadata: empty content, everything is in tags.
    if (event.content.isNotEmpty) {
      return invalid('metadata 10154 lleva content vacío');
    }
    for (final name in ['title', 'image', 'description']) {
      final reason = single(name, required: true, url: name == 'image');
      if (reason != null) return reason;
    }
    final sites = <String>{};
    for (final tag in tags('website')) {
      if (tag.length != 2 || !_validWebUrl(tag[1])) {
        return invalid('website de 10154 debe ser URL http(s)');
      }
      if (!sites.add(tag[1])) {
        return invalid('website repetido en 10154');
      }
    }
    final authors = <String>{};
    for (final tag in tags('p')) {
      if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
        return invalid(
          'p de 10154 debe ser pubkey hex64 '
          'con rol opcional',
        );
      }
      if (tag.length == 3 && !_roles.contains(tag[2])) {
        return invalid(
          'rol de autor en 10154 debe ser '
          'host, cohost o editor',
        );
      }
      if (!authors.add(tag[1])) {
        return invalid('autor p repetido en 10154');
      }
    }
    return null;
  }

  if (event.kind == 54) {
    // Episode: the content is the markdown, and may be empty.
    var reason = single('title', required: true);
    if (reason != null) return reason;
    reason = single('image', required: false, url: true);
    if (reason != null) return reason;
    reason = single('description', required: false);
    if (reason != null) return reason;
    final audios = tags('audio');
    if (audios.isEmpty) {
      return invalid('episodio 54 sin tag audio');
    }
    final urls = <String>{};
    for (final tag in audios) {
      if (tag.length < 2 || tag.length > 3 || !_validWebUrl(tag[1])) {
        return invalid(
          'audio de 54 debe ser URL http(s) '
          'con media type opcional',
        );
      }
      if (tag.length == 3 && !_mediaAudio.hasMatch(tag[2])) {
        return invalid(
          'media type de audio en 54 debe ser '
          'audio/<subtipo>',
        );
      }
      if (!urls.add(tag[1])) {
        return invalid('audio repetido en episodio 54');
      }
    }
    return null;
  }

  // 10064 authored / 10054 favorites: the item shape is
  // already validated by NIP-51 (lib/lists.dart); what is
  // specific to F4 is closed here: no repeated items and,
  // in 10064, only podcast `p` items (a `url` there is a
  // favorite, not authored).
  final seen = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty || (tag[0] != 'p' && tag[0] != 'url')) continue;
    if (event.kind == 10064 && tag[0] == 'url') {
      return invalid('lista authored 10064 solo lleva ítems p');
    }
    if (tag.length < 2 || tag[1].isEmpty) {
      return invalid('ítem ${tag[0]} sin valor en kind ${event.kind}');
    }
    if (tag[0] == 'p' && !_hex64.hasMatch(tag[1])) {
      return invalid('ítem p no es hex64 en kind ${event.kind}');
    }
    if (tag[0] == 'url' && !_validWebUrl(tag[1])) {
      return invalid('ítem url no es URL http(s) en 10054');
    }
    if (!seen.add('${tag[0]}:${tag[1]}')) {
      return invalid('ítem ${tag[0]} repetido en kind ${event.kind}');
    }
  }
  return null;
}
