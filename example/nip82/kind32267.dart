// NIP-82, kind 32267: a software application listing.
//
// The addressable listing names the app with `d` (its app
// id, reverse-domain style) and `name`, lists the platforms
// it runs on with Appendix A `f` tags, and may add a
// `summary`, `icon`/`image` URLs, `t` hashtags, a web `url`,
// a cloneable `repository`, an `a` pointer to its NIP-34
// repository (kind 30617) and an SPDX `license`. A newer
// listing from the same author with the same `d` replaces
// the old one. Releases (kind 30063), assets (kind 3063),
// curation sets (kind 30267), identity proofs (kind 30509)
// and relay catalogs (kind 10067) complete the NIP.
//
// The relay validates the shape, stores and broadcasts it:
// checking that downloads match their hashes or that a
// certificate really signed an APK is up to the installing
// client.
//
// Run it from the package root:
//
//   dart run example/nip82/kind32267.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/software.dart';

void main() {
  final dev = ClavesNostr.generar();
  const appId = 'org.example.ndart';

  // Full listing: platforms, summary, icon, repository and
  // license.
  final listing = Evento.crear(
    dev,
    kind: 32267,
    content: '# ndart\n\nA Nostr relay in Dart + SQLite.',
    tags: [
      ['d', appId],
      ['name', 'ndart'],
      ['f', 'android-arm64-v8a'],
      ['f', 'linux-x86_64'],
      ['summary', 'A Nostr relay in Dart'],
      ['icon', 'https://example.com/icon.png'],
      ['t', 'nostr'],
      ['t', 'relay'],
      ['url', 'https://example.com/ndart'],
      ['repository', 'git@example.com:ndart.git'],
      ['a', '30617:${dev.publica}:ndart', 'wss://relay.example.com'],
      ['license', 'MIT'],
    ],
  );
  print('listing: ${motivoSoftwareInvalido(listing) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: no
  // `name`, an unknown platform, and a repeated platform.
  final noName = Evento.crear(
    dev,
    kind: 32267,
    content: '',
    tags: [
      ['d', appId],
      ['f', 'linux-x86_64'],
    ],
  );
  print('no name: ${motivoSoftwareInvalido(noName)}');

  final badPlatform = Evento.crear(
    dev,
    kind: 32267,
    content: '',
    tags: [
      ['d', appId],
      ['name', 'ndart'],
      ['f', 'plan9-mips'],
    ],
  );
  print('bad platform: ${motivoSoftwareInvalido(badPlatform)}');

  final repeated = Evento.crear(
    dev,
    kind: 32267,
    content: '',
    tags: [
      ['d', appId],
      ['name', 'ndart'],
      ['f', 'linux-x86_64'],
      ['f', 'linux-x86_64'],
    ],
  );
  print('repeated platform: ${motivoSoftwareInvalido(repeated)}');
}
