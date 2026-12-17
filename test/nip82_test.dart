/// Test NIP-82 por WebSocket: ficha 32267 completa en vivo
/// y reemplazo por autor+`d`, assets 3063 Android APK (con
/// `version_code` y hash de certificado) y Linux, release
/// 30063 con `d=i@version` apuntando a ambos, set de
/// curaduría 30267, prueba de certificado 30509 y catálogo
/// de relays 10067 con reemplazo; filtros `#f`/`#i`/`#d`.
/// Rechazos sin guardar ni pisar lo válido: ficha sin
/// `name`/`f`, plataforma desconocida o repetida, `icon`/
/// `repository`/`a`/`license` mal formados; release con
/// `d` que no es `i@version`, canal en mayúsculas, sin
/// assets o con `e` repetido; asset con MIME fuera del
/// Apéndice C, `x` corto, Android sin `version_code`, APK
/// sin `apk_certificate_hash`, `size` cero,
/// `supported_nip` repetido, `commit` corto; set sin `f`,
/// con dos `f` o con `a` que no es ficha; prueba con `d`
/// corto, firma no base64, `expiry` vencido o `revoked`
/// repetido; catálogo con relay http, marca mala, relay
/// repetido o privados en texto plano. NIP-11 declara 82
/// (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-82: aplicaciones de software', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final dev = NostrKeys.generate();
    final usuaria = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cDev = await rt.conectar();
    final cUsuaria = await rt.conectar();
    final cLector = await rt.conectar();
    const appId = 'org.ejemplo.ndart';
    final coordApp = '32267:${dev.publicKey}:$appId';
    final hashCert = 'ab' * 32;

    List<List<String>> ficha({String nombre = 'ndart'}) => [
          ['d', appId],
          ['name', nombre],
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

    // Ficha en vivo y guardada.
    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [32267]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');
    final ficha1 = Event.create(dev,
        kind: 32267,
        content: '# ndart\n\nRelay en Dart + SQLite.',
        tags: ficha(),
        createdAt: ahora);
    expect((await publicar(cDev, ficha1))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], ficha1.id);
    cLector.enviar(['CLOSE', 'vivo']);

    // Reemplazo por autor+d: queda solo la versión nueva.
    final ficha2 = Event.create(dev,
        kind: 32267,
        content: '# ndart 2',
        tags: ficha(nombre: 'ndart relay'),
        createdAt: ahora + 10);
    expect((await publicar(cDev, ficha2))[2], isTrue);
    var r = await pedir(cLector, 'q-ficha', {
      'kinds': [32267],
      '#d': [appId]
    });
    expect(r.eventos.map((e) => e['id']), [ficha2.id]);

    // Assets: APK Android y binario Linux.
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
        createdAt: ahora + 20);
    expect((await publicar(cDev, assetApk))[2], isTrue);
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
        createdAt: ahora + 21);
    expect((await publicar(cDev, assetLinux))[2], isTrue);

    // Release que apunta a ambos assets.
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
        createdAt: ahora + 22);
    expect((await publicar(cDev, release))[2], isTrue);

    // Set de curaduría de la usuaria, catálogo y prueba.
    final set = Event.create(usuaria,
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
        createdAt: ahora + 23);
    expect((await publicar(cUsuaria, set))[2], isTrue);

    final catalogo1 = Event.create(usuaria,
        kind: 10067,
        content: '',
        tags: [
          ['r', 'wss://relay.ejemplo.org'],
          ['r', 'wss://otro.ejemplo.org', 'read'],
        ],
        createdAt: ahora + 24);
    expect((await publicar(cUsuaria, catalogo1))[2], isTrue);
    final catalogo2 = Event.create(usuaria,
        kind: 10067,
        content: 'cifrado-nip44-simulado',
        tags: [
          ['r', 'wss://relay.ejemplo.org', 'write'],
        ],
        createdAt: ahora + 25);
    expect((await publicar(cUsuaria, catalogo2))[2], isTrue);
    r = await pedir(cLector, 'q-catalogo', {
      'kinds': [10067],
      'authors': [usuaria.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [catalogo2.id]);

    final prueba = Event.create(dev,
        kind: 30509,
        content: '',
        tags: [
          ['d', hashCert],
          ['signature', base64Encode(List.filled(64, 7))],
          ['expiry', '${ahora + 86400}'],
        ],
        createdAt: ahora + 26);
    expect((await publicar(cDev, prueba))[2], isTrue);

    // Filtros por plataforma, app y certificado.
    r = await pedir(cLector, 'q-f', {
      'kinds': [32267, 30063, 3063, 30267],
      '#f': ['linux-x86_64']
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {ficha2.id, release.id, assetLinux.id, set.id});
    r = await pedir(cLector, 'q-i', {
      'kinds': [30063, 3063],
      '#i': [appId]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {release.id, assetApk.id, assetLinux.id});
    r = await pedir(cLector, 'q-cert', {
      'kinds': [30509],
      '#d': [hashCert]
    });
    expect(r.eventos.map((e) => e['id']), [prueba.id]);

    // Rechazos: nada de esto se guarda ni pisa lo válido.
    var seq = 40;
    Event ev(int kind, List<List<String>> tags, {String content = ''}) =>
        Event.create(dev,
            kind: kind, content: content, tags: tags, createdAt: ahora + seq++);
    List<List<String>> fichaBase() => [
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
    final invalidos = <(String, Event)>[
      ('ficha sin name', ev(32267, fichaBase()..removeAt(1))),
      ('ficha sin f', ev(32267, fichaBase()..removeAt(2))),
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
        ev(32267, fichaBase()..[2] = ['f', 'linux-x86'])
      ),
      (
        'plataforma repetida',
        ev(32267, fichaBase()..add(['f', 'linux-x86_64']))
      ),
      ('icon no URL', ev(32267, fichaBase()..add(['icon', 'icono.png']))),
      (
        'repository ftp',
        ev(32267, fichaBase()..add(['repository', 'ftp://ejemplo.org/x']))
      ),
      (
        'a que no es repo 30617',
        ev(32267, fichaBase()..add(['a', '30023:${dev.publicKey}:guia']))
      ),
      (
        'license no SPDX',
        ev(32267, fichaBase()..add(['license', 'MIT License']))
      ),
      (
        'release d no es i@version',
        ev(30063, releaseBase()..[2] = ['d', '$appId@9.9.8'])
      ),
      (
        'release canal mayúsculas',
        ev(30063, releaseBase()..[3] = ['c', 'BETA'])
      ),
      ('release sin assets', ev(30063, releaseBase()..removeAt(5))),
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
          ['expiry', '${ahora + 1000}'],
        ])
      ),
      (
        'prueba firma no base64',
        ev(30509, [
          ['d', '56' * 32],
          ['signature', '!!!'],
          ['expiry', '${ahora + 1000}'],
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
          ['expiry', '$ahora'],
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
          ['expiry', '${ahora + 100000}'],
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
    for (final (nombre, evento) in invalidos) {
      final ok = await publicar(cDev, evento);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-82'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Solo quedaron los válidos (ficha y catálogo nuevos).
    r = await pedir(cLector, 'q-todo', {
      'kinds': [32267, 30063, 3063, 30267, 30509, 10067]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      ficha2.id,
      assetApk.id,
      assetLinux.id,
      release.id,
      set.id,
      prueba.id,
      catalogo2.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(82));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
