/// NIP-82 test over WebSocket: complete 32267 card live
/// and replacement by author+`d`, assets 3063 Android APK (with
/// `version_code` and certificate hash) and Linux, release
/// 30063 with `d=i@version` pointing to both, curation
/// set 30267, certificate proof 30509 and relay catalog
/// 10067 with replacement; `#f`/`#i`/`#d` filters.
/// Rejections without storing or clobbering the valid: card without
/// `name`/`f`, unknown or repeated platform, malformed `icon`/
/// `repository`/`a`/`license`; release with
/// `d` that is not `i@version`, uppercase channel, without
/// assets or with repeated `e`; asset with MIME outside
/// Appendix C, short `x`, Android without `version_code`, APK
/// without `apk_certificate_hash`, zero `size`,
/// repeated `supported_nip`, short `commit`; set without `f`,
/// with two `f` or with `a` that is not a card; proof with short
/// `d`, non-base64 signature, expired `expiry` or repeated
/// `revoked`; catalog with http relay, bad mark, repeated
/// relay or plaintext private items. NIP-11 declares 82
/// (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-82: software applications', () async {
    final rt = await start();
    addTearDown(rt.close);
    final dev = NostrKeys.generate();
    final user = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cDev = await rt.connect();
    final cUser = await rt.connect();
    final cReader = await rt.connect();
    const appId = 'org.ejemplo.ndart';
    final coordApp = '32267:${dev.publicKey}:$appId';
    final hashCert = 'ab' * 32;

    List<List<String>> card({String name = 'ndart'}) => [
          ['d', appId],
          ['name', name],
          ['f', 'android-arm64-v8a'],
          ['f', 'linux-x86_64'],
          ['summary', 'Relay Nostr en Dart'],
          ['icon', 'https://ejemplo.org/icono.png'],
          ['image', 'https://ejemplo.org/captura1.png'],
          ['image', 'https://ejemplo.org/captura2.png'],
          ['t', 'nostr'],
          ['t', 'relay'],
          ['url', 'https://ejemplo.org/ndart'],
          ['repository', 'git@ejemplo.org:ndart.git'],
          ['a', '30617:${dev.publicKey}:ndart', 'wss://relay.ejemplo.org'],
          ['license', 'MIT'],
        ];

    // Card live and stored.
    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [32267]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');
    final card1 = Event.create(dev,
        kind: 32267,
        content: '# ndart\n\nRelay en Dart + SQLite.',
        tags: card(),
        createdAt: now);
    expect((await publish(cDev, card1))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], card1.id);
    cReader.send(['CLOSE', 'vivo']);

    // Replacement by author+d: only the new version remains.
    final card2 = Event.create(dev,
        kind: 32267,
        content: '# ndart 2',
        tags: card(name: 'ndart relay'),
        createdAt: now + 10);
    expect((await publish(cDev, card2))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q-ficha', {
      'kinds': [32267],
      '#d': [appId]
    });
    expect(r.events.map((e) => e['id']), [card2.id]);

    // Assets: Android APK and Linux binary.
    final assetApk = Event.create(dev,
        kind: 3063,
        content: '',
        tags: [
          ['i', appId],
          ['x', 'cd' * 32],
          ['version', '1.2.3'],
          ['m', 'application/vnd.android.package-archive'],
          ['f', 'android-arm64-v8a'],
          ['url', 'https://ejemplo.org/ndart-1.2.3.apk'],
          ['size', '1234567'],
          ['min_platform_version', '26'],
          ['supported_nip', '01'],
          ['supported_nip', '82'],
          ['filename', 'ndart-1.2.3.apk'],
          ['commit', 'e' * 40],
          ['version_code', '10203'],
          ['apk_certificate_hash', hashCert],
        ],
        createdAt: now + 20);
    expect((await publish(cDev, assetApk))[2], isTrue);
    final assetLinux = Event.create(dev,
        kind: 3063,
        content: '',
        tags: [
          ['i', appId],
          ['x', 'ef' * 32],
          ['version', 'v1.2.3'],
          ['m', 'application/vnd.appimage'],
          ['f', 'linux-x86_64'],
          ['url', 'https://ejemplo.org/ndart-1.2.3.AppImage'],
          ['variant', 'offline'],
        ],
        createdAt: now + 21);
    expect((await publish(cDev, assetLinux))[2], isTrue);

    // Release pointing to both assets.
    final release = Event.create(dev,
        kind: 30063,
        content: 'Notas de la versión 1.2.3',
        tags: [
          ['i', appId],
          ['version', '1.2.3'],
          ['d', '$appId@1.2.3'],
          ['c', 'main'],
          ['f', 'android-arm64-v8a'],
          ['f', 'linux-x86_64'],
          ['e', assetApk.id, 'wss://relay.ejemplo.org'],
          ['e', assetLinux.id],
        ],
        createdAt: now + 22);
    expect((await publish(cDev, release))[2], isTrue);

    // User curation set, catalog and proof.
    final set = Event.create(user,
        kind: 30267,
        content: '',
        tags: [
          ['d', 'mis-apps'],
          ['title', 'Apps que uso'],
          ['description', 'Relays y clientes'],
          ['image', 'https://ejemplo.org/apps.png'],
          ['f', 'linux-x86_64'],
          ['a', coordApp, 'wss://relay.ejemplo.org'],
        ],
        createdAt: now + 23);
    expect((await publish(cUser, set))[2], isTrue);

    final catalog1 = Event.create(user,
        kind: 10067,
        content: '',
        tags: [
          ['r', 'wss://relay.ejemplo.org'],
          ['r', 'wss://otro.ejemplo.org', 'read'],
        ],
        createdAt: now + 24);
    expect((await publish(cUser, catalog1))[2], isTrue);
    final catalog2 = Event.create(user,
        kind: 10067,
        content: 'cifrado-nip44-simulado',
        tags: [
          ['r', 'wss://relay.ejemplo.org', 'write'],
        ],
        createdAt: now + 25);
    expect((await publish(cUser, catalog2))[2], isTrue);
    r = await reqUntilEose(cReader, 'q-catalogo', {
      'kinds': [10067],
      'authors': [user.publicKey]
    });
    expect(r.events.map((e) => e['id']), [catalog2.id]);

    final proof = Event.create(dev,
        kind: 30509,
        content: '',
        tags: [
          ['d', hashCert],
          ['signature', base64Encode(List.filled(64, 7))],
          ['expiry', '${now + 86400}'],
        ],
        createdAt: now + 26);
    expect((await publish(cDev, proof))[2], isTrue);

    // Filters by platform, app and certificate.
    r = await reqUntilEose(cReader, 'q-f', {
      'kinds': [32267, 30063, 3063, 30267],
      '#f': ['linux-x86_64']
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {card2.id, release.id, assetLinux.id, set.id});
    r = await reqUntilEose(cReader, 'q-i', {
      'kinds': [30063, 3063],
      '#i': [appId]
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {release.id, assetApk.id, assetLinux.id});
    r = await reqUntilEose(cReader, 'q-cert', {
      'kinds': [30509],
      '#d': [hashCert]
    });
    expect(r.events.map((e) => e['id']), [proof.id]);

    // Rejections: none of this is stored nor clobbers the valid.
    var seq = 40;
    Event ev(int kind, List<List<String>> tags, {String content = ''}) =>
        Event.create(dev,
            kind: kind, content: content, tags: tags, createdAt: now + seq++);
    List<List<String>> cardBase() => [
          ['d', appId],
          ['name', 'ndart'],
          ['f', 'linux-x86_64'],
        ];
    List<List<String>> releaseBase() => [
          ['i', appId],
          ['version', '9.9.9'],
          ['d', '$appId@9.9.9'],
          ['c', 'beta'],
          ['f', 'linux-x86_64'],
          ['e', assetLinux.id],
        ];
    List<List<String>> assetBase() => [
          ['i', appId],
          ['x', '12' * 32],
          ['version', '9.9.9'],
          ['m', 'application/vnd.appimage'],
          ['f', 'linux-x86_64'],
        ];
    final invalid = <(String, Event)>[
      ('card without name', ev(32267, cardBase()..removeAt(1))),
      ('card without f', ev(32267, cardBase()..removeAt(2))),
      (
        'ficha d con @',
        ev(32267, [
          ['d', 'org@ejemplo'],
          ['name', 'x'],
          ['f', 'linux-x86_64'],
        ])
      ),
      (
        'plataforma desconocida',
        ev(32267, cardBase()..[2] = ['f', 'linux-x86'])
      ),
      (
        'plataforma repetida',
        ev(32267, cardBase()..add(['f', 'linux-x86_64']))
      ),
      ('icon not a URL', ev(32267, cardBase()..add(['icon', 'icono.png']))),
      (
        'repository ftp',
        ev(32267, cardBase()..add(['repository', 'ftp://ejemplo.org/x']))
      ),
      (
        'a que no es repo 30617',
        ev(32267, cardBase()..add(['a', '30023:${dev.publicKey}:guia']))
      ),
      (
        'license no SPDX',
        ev(32267, cardBase()..add(['license', 'MIT License']))
      ),
      (
        'release d no es i@version',
        ev(30063, releaseBase()..[2] = ['d', '$appId@9.9.8'])
      ),
      (
        'release canal mayúsculas',
        ev(30063, releaseBase()..[3] = ['c', 'BETA'])
      ),
      ('release without assets', ev(30063, releaseBase()..removeAt(5))),
      (
        'release e repetido',
        ev(30063, releaseBase()..add(['e', assetLinux.id]))
      ),
      (
        'asset MIME zip genérico',
        ev(3063, assetBase()..[3] = ['m', 'application/zip'])
      ),
      ('asset x corto', ev(3063, assetBase()..[1] = ['x', 'abcd'])),
      (
        'asset Android sin version_code',
        ev(3063, assetBase()..[4] = ['f', 'android-arm64-v8a'])
      ),
      (
        'APK sin hash de certificado',
        ev(3063, [
          ['i', appId],
          ['x', '34' * 32],
          ['version', '9.9.9'],
          ['m', 'application/vnd.android.package-archive'],
          ['f', 'android-arm64-v8a'],
          ['version_code', '90909'],
        ])
      ),
      ('asset size cero', ev(3063, assetBase()..add(['size', '0']))),
      (
        'supported_nip repetido',
        ev(
            3063,
            assetBase()
              ..add(['supported_nip', '01'])
              ..add(['supported_nip', '01']))
      ),
      ('commit corto', ev(3063, assetBase()..add(['commit', 'abc123']))),
      (
        'set sin f',
        ev(30267, [
          ['d', 's1'],
          ['a', coordApp],
        ])
      ),
      (
        'set con dos f',
        ev(30267, [
          ['d', 's2'],
          ['f', 'linux-x86_64'],
          ['f', 'darwin-arm64'],
          ['a', coordApp],
        ])
      ),
      (
        'set a que no es ficha',
        ev(30267, [
          ['d', 's3'],
          ['f', 'linux-x86_64'],
          ['a', '30023:${dev.publicKey}:guia'],
        ])
      ),
      (
        'prueba d corto',
        ev(30509, [
          ['d', 'abcd'],
          [
            'signature',
            base64Encode([1, 2, 3])
          ],
          ['expiry', '${now + 1000}'],
        ])
      ),
      (
        'prueba firma no base64',
        ev(30509, [
          ['d', '56' * 32],
          ['signature', '!!!'],
          ['expiry', '${now + 1000}'],
        ])
      ),
      (
        'prueba expiry vencido',
        ev(30509, [
          ['d', '78' * 32],
          [
            'signature',
            base64Encode([1, 2, 3])
          ],
          ['expiry', '$now'],
        ])
      ),
      (
        'prueba revoked repetido',
        ev(30509, [
          ['d', '9a' * 32],
          [
            'signature',
            base64Encode([1, 2, 3])
          ],
          ['expiry', '${now + 100000}'],
          ['revoked', 'clave perdida'],
          ['revoked', 'otra'],
        ])
      ),
      (
        'catálogo relay http',
        ev(10067, [
          ['r', 'https://relay.ejemplo.org'],
        ])
      ),
      (
        'catálogo marca mala',
        ev(10067, [
          ['r', 'wss://relay.ejemplo.org', 'both'],
        ])
      ),
      (
        'catálogo relay repetido',
        ev(10067, [
          ['r', 'wss://relay.ejemplo.org', 'read'],
          ['r', 'wss://relay.ejemplo.org', 'write'],
        ])
      ),
      (
        'catálogo privados en texto plano',
        ev(
            10067,
            [
              ['r', 'wss://relay.ejemplo.org'],
            ],
            content: '[["r","wss://privado.ejemplo.org"]]')
      ),
    ];
    for (final (name, event) in invalid) {
      final ok = await publish(cDev, event);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-82'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // Only the valid ones remained (new card and catalog).
    r = await reqUntilEose(cReader, 'q-todo', {
      'kinds': [32267, 30063, 3063, 30267, 30509, 10067]
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      card2.id,
      assetApk.id,
      assetLinux.id,
      release.id,
      set.id,
      proof.id,
      catalog2.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(82));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
