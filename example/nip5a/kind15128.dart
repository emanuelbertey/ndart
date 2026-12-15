// NIP-5A, kind 15128: root manifest of a static site (nsite).
//
// The manifest lists the site files as `path` tags: an
// absolute path ending in a file with extension, plus the
// SHA-256 hex hash of that file's Blossom blob. The optional
// `x` aggregate tag hashes the sorted `hash space path`
// lines, so one hash names the whole version; `server` tags
// say where the blobs live, and `title`/`description`/
// `source`/`app` describe the site. A root manifest carries
// no `d` tag: there is one per author and a newer one
// replaces it. Named sites use kind 35128 with a short `d`,
// and kind 5128 snapshots freeze one version.
//
// The relay hosts and downloads nothing: it validates the
// shape (recomputing the aggregate), stores, broadcasts and
// filters manifests by `#d`/`#x`/`#a` for host servers.
//
// Run it from the package root:
//
//   dart run example/nip5a/kind15128.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/sitio_nsite.dart';

void main() {
  final autora = ClavesNostr.generar();
  final paths = [
    ['path', '/index.html', 'a' * 64],
    ['path', '/about.html', 'b' * 64],
  ];
  final agregado = hashAgregadoNsite(paths);

  // Root site: paths, matching aggregate, Blossom server and
  // the optional description tags.
  final raiz = Evento.crear(
    autora,
    kind: kindRaizNsite,
    content: '',
    tags: [
      ...paths,
      ['x', agregado, 'aggregate'],
      ['server', 'https://blossom.example.com'],
      ['title', 'My Nostr Site'],
      ['description', 'A static website hosted on Nostr'],
      ['source', 'https://github.com/example/my-nostr-site'],
    ],
  );
  print('root site: ${motivoSitioNsiteInvalido(raiz) ?? 'ok'}');

  // Named site: kind 35128 with a 1-13 character `d`.
  final nombrado = Evento.crear(
    autora,
    kind: kindNombradoNsite,
    content: '',
    tags: [
      ['d', 'blog'],
      ...paths,
      ['x', agregado, 'aggregate'],
    ],
  );
  print('named site: ${motivoSitioNsiteInvalido(nombrado) ?? 'ok'}');

  // Snapshot: kind 5128 copies the paths, must carry the
  // aggregate and one `a` back to its manifest.
  final snapshot = Evento.crear(
    autora,
    kind: kindSnapshotNsite,
    content: '',
    tags: [
      ...paths,
      ['x', agregado, 'aggregate'],
      ['a', '$kindRaizNsite:${autora.publica}:'],
    ],
  );
  print('snapshot: ${motivoSitioNsiteInvalido(snapshot) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: a `d`
  // on the root, a repeated path, and an aggregate that does
  // not match the signed paths.
  final conD = Evento.crear(
    autora,
    kind: kindRaizNsite,
    content: '',
    tags: [
      ['d', 'blog'],
      ...paths,
    ],
  );
  print('root with d: ${motivoSitioNsiteInvalido(conD)}');

  final repetido = Evento.crear(
    autora,
    kind: kindRaizNsite,
    content: '',
    tags: [
      ['path', '/index.html', 'a' * 64],
      ['path', '/index.html', 'b' * 64],
    ],
  );
  print('repeated path: ${motivoSitioNsiteInvalido(repetido)}');

  final agregadoMalo = Evento.crear(
    autora,
    kind: kindRaizNsite,
    content: '',
    tags: [
      ...paths,
      ['x', 'c' * 64, 'aggregate'],
    ],
  );
  print('wrong aggregate: ${motivoSitioNsiteInvalido(agregadoMalo)}');
}
