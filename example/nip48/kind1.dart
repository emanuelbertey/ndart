// NIP-48, kind 1: a note bridged from another protocol.
//
// A bridge republishes an outside object (an ActivityPub
// post, an AT Protocol post, an RSS item, a web page) as
// a Nostr event and marks where it came from with one
// `proxy` tag: ["proxy", id, protocol]. The id is the
// source object's own, universally unique, so clients
// can reconcile duplicates bridged by different bridges
// or link back to the original. The tag can ride on any
// kind, not only kind 1.
//
// The relay stores and relays the event as-is; it does
// not fetch the outside object. It only validates the
// tag's shape: at most one `proxy`, exactly three
// elements, a lowercase protocol token, and an id in
// that protocol's format (http(s) URL for
// activitypub/web, plus a guid fragment for rss, an AT
// URI for atproto; unknown protocols just need a
// non-empty, space-free id). A note without `proxy` is
// an ordinary event and is always fine.
//
// Run it from the package root:
//
//   dart run example/nip48/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/puenteado.dart';

void main() {
  final claves = ClavesNostr.generar();

  // Bridged from ActivityPub: the id is the object's URL.
  final puenteada = Evento.crear(
    claves,
    kind: 1,
    content: 'hello from the fediverse',
    tags: [
      [
        'proxy',
        'https://social.example.com/objects/8f6fac53-4f66-4c6e',
        'activitypub',
      ],
    ],
  );
  print('activitypub: ${motivoPuenteadoInvalido(puenteada) ?? 'ok'}');
  print('tags: ${puenteada.tags}');

  // The other known protocols, plus an unknown one: the
  // list can be extended, so `matrix` is accepted with
  // any non-empty, space-free id.
  for (final tag in [
    [
      'proxy',
      'at://did:plc:zhbjlbmir5dganqhueg7y4i3/app.bsky.feed.post/3jt5hlibeol2i',
      'atproto',
    ],
    ['proxy', 'https://example.com/feed.xml#item-42', 'rss'],
    ['proxy', 'https://example.com/status/20', 'web'],
    ['proxy', '!evento123:example.org', 'matrix'],
  ]) {
    final evento = Evento.crear(claves, kind: 1, content: 'x', tags: [tag]);
    print('${tag[2]}: ${motivoPuenteadoInvalido(evento) ?? 'ok'}');
  }

  // Broken shapes the relay rejects without storing: an
  // rss id without its guid fragment would point at the
  // whole feed, and two `proxy` tags would leave the
  // source ambiguous.
  final sinGuid = Evento.crear(
    claves,
    kind: 1,
    content: 'x',
    tags: [
      ['proxy', 'https://example.com/feed.xml', 'rss'],
    ],
  );
  print('rss without guid: ${motivoPuenteadoInvalido(sinGuid)}');

  final duplicada = Evento.crear(
    claves,
    kind: 1,
    content: 'x',
    tags: [
      ['proxy', 'https://example.com/1', 'web'],
      ['proxy', 'https://example.com/2', 'web'],
    ],
  );
  print('duplicated: ${motivoPuenteadoInvalido(duplicada)}');

  // No `proxy` tag: an ordinary note, always accepted.
  final comun = Evento.crear(claves, kind: 1, content: 'plain note');
  print('no proxy: ${motivoPuenteadoInvalido(comun) ?? 'ok'}');
}
