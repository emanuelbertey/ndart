/// Test NIP-C0 por WebSocket: fragmento de código kind
/// 1337 del ejemplo de la spec en vivo, mínimo sin tags,
/// multi-licencia con referencia + deps + repo coordenada
/// NIP-34 con hint, lenguaje `c++` y filtro `#l` (el `l`
/// acá es lenguaje, no etiqueta NIP-32: con un `L` de
/// auto-reporte al lado igual entra). Rechazos sin
/// guardar: content vacío, `l` en mayúscula/con
/// espacios/repetido, `name` con ruta, `extension` con
/// punto, `description`/`runtime` repetidos, `license`
/// no SPDX/repetida/con referencia no http, `dep`
/// vacío/repetido, `repo` que no es URL ni coordenada
/// 30617, coordenada con pubkey corta o hint http y dos
/// `repo`. NIP-11 declara C0 en extensiones (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-C0: fragmentos de código', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final dev = NostrKeys.generate();
    final lector = await rt.conectar();
    final cDev = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Ejemplo de la spec, en vivo.
    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1337]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');
    final ejemplo = Event.create(dev,
        kind: 1337,
        content: 'function helloWorld() {\n'
            "  console.log('Hello, Nostr!');\n"
            '}\n\nhelloWorld();',
        tags: [
          ['l', 'javascript'],
          ['extension', 'js'],
          ['name', 'hello-world.js'],
          [
            'description',
            'A basic JavaScript function that prints '
                "'Hello, Nostr!' to the console"
          ],
          ['runtime', 'node v18.15.0'],
          ['license', 'MIT'],
          ['repo', 'https://github.com/nostr-protocol/nostr'],
        ],
        createdAt: ahora);
    expect((await publicar(cDev, ejemplo))[2], isTrue);
    var m = await lector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], ejemplo.id);
    lector.enviar(['CLOSE', 'vivo']);

    // Mínimo: solo código, sin tags opcionales.
    final minimo = Event.create(dev,
        kind: 1337, content: 'print("hola")', createdAt: ahora + 1);
    expect((await publicar(cDev, minimo))[2], isTrue);

    // Multi-licencia con referencia, deps y repo como
    // coordenada NIP-34 con hint; L de auto-reporte al
    // lado del l-lenguaje no lo convierte en etiqueta.
    final completo = Event.create(dev,
        kind: 1337,
        content: 'fn main() {}',
        tags: [
          ['l', 'rust'],
          ['extension', 'rs'],
          ['name', 'main.rs'],
          ['license', 'MIT', 'https://ejemplo.org/licencia-mit'],
          ['license', 'Apache-2.0'],
          ['dep', 'serde 1.0'],
          ['dep', 'tokio 1'],
          ['repo', '30617:${dev.publicKey}:ndart', 'wss://relay.ejemplo.org'],
          ['L', 'ugc'],
          ['t', 'rust'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cDev, completo))[2], isTrue);

    // Lenguaje con símbolos: c++ vale en minúscula.
    final cpp = Event.create(dev,
        kind: 1337,
        content: 'int main() { return 0; }',
        tags: [
          ['l', 'c++'],
          ['extension', 'cpp'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cDev, cpp))[2], isTrue);

    // Filter por lenguaje.
    var r = await pedir(lector, 'q-rust', {
      'kinds': [1337],
      '#l': ['rust']
    });
    expect(r.eventos.map((e) => e['id']), [completo.id]);

    final invalidos = <(String, String, List<List<String>>)>[
      ('content vacío', '   ', []),
      (
        'l en mayúscula',
        'x',
        [
          ['l', 'Rust']
        ]
      ),
      (
        'l con espacios',
        'x',
        [
          ['l', 'objective c']
        ]
      ),
      (
        'l repetido',
        'x',
        [
          ['l', 'rust'],
          ['l', 'go']
        ]
      ),
      (
        'name con ruta',
        'x',
        [
          ['name', 'src/main.rs']
        ]
      ),
      (
        'extension con punto',
        'x',
        [
          ['extension', '.rs']
        ]
      ),
      (
        'description repetida',
        'x',
        [
          ['description', 'uno'],
          ['description', 'dos']
        ]
      ),
      (
        'runtime repetido',
        'x',
        [
          ['runtime', 'node v18'],
          ['runtime', 'node v20']
        ]
      ),
      (
        'license no SPDX',
        'x',
        [
          ['license', 'MIT OR Apache']
        ]
      ),
      (
        'license repetida',
        'x',
        [
          ['license', 'MIT'],
          ['license', 'MIT']
        ]
      ),
      (
        'license referencia no http',
        'x',
        [
          ['license', 'MIT', 'ftp://ejemplo.org/mit']
        ]
      ),
      (
        'dep vacío',
        'x',
        [
          ['dep', '']
        ]
      ),
      (
        'dep repetido',
        'x',
        [
          ['dep', 'serde'],
          ['dep', 'serde']
        ]
      ),
      (
        'repo ni URL ni coordenada',
        'x',
        [
          ['repo', 'mi-repo']
        ]
      ),
      (
        'repo coordenada pubkey corta',
        'x',
        [
          ['repo', '30617:abcd:ndart']
        ]
      ),
      (
        'repo hint http',
        'x',
        [
          ['repo', '30617:${dev.publicKey}:ndart', 'https://relay.ejemplo.org']
        ]
      ),
      (
        'dos repo',
        'x',
        [
          ['repo', 'https://ejemplo.org/a'],
          ['repo', 'https://ejemplo.org/b']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, contenido, tags) = invalidos[i];
      final ev = Event.create(dev,
          kind: 1337,
          content: contenido,
          tags: tags,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cDev, ev);
      expect(ok[2], isFalse, reason: '$nombre: $ok');
      expect(ok[3], contains('NIP-C0'), reason: '$nombre: $ok');
      print('rechazo $nombre: ${ok[3]}');
    }

    // Guardados solo los válidos.
    r = await pedir(lector, 'q-todos', {
      'kinds': [1337]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {ejemplo.id, minimo.id, completo.id, cpp.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']} '
        'extensiones: ${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('C0'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
