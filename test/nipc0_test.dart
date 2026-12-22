// NIP-C0 test over WebSocket: spec example code snippet
// kind 1337 live, minimal without tags,
// multi-license with reference + deps + NIP-34 repo
// coordinate with hint, `c++` language and `#l` filter (the `l`
// here is language, not NIP-32 label: with a self-report `L`
// beside it still gets in). Rejections without
// storing: empty content, uppercase/with-spaces/
// repeated `l`, `name` with path, `extension` with
// dot, repeated `description`/`runtime`, non-SPDX/
// repeated `license`/with non-http reference, empty/
// repeated `dep`, `repo` that is neither URL nor 30617
// coordinate, coordinate with short pubkey or http hint and two
// `repo`. NIP-11 declares C0 in extensions (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-C0: code snippets', () async {
    final rt = await start();
    addTearDown(rt.close);
    final dev = NostrKeys.generate();
    final reader = await rt.connect();
    final cDev = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Spec example, live.
    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1337],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');
    final example = Event.create(
      dev,
      kind: 1337,
      content:
          'function helloWorld() {\n'
          "  console.log('Hello, Nostr!');\n"
          '}\n\nhelloWorld();',
      tags: [
        ['l', 'javascript'],
        ['extension', 'js'],
        ['name', 'hello-world.js'],
        [
          'description',
          'A basic JavaScript function that prints '
              "'Hello, Nostr!' to the console",
        ],
        ['runtime', 'node v18.15.0'],
        ['license', 'MIT'],
        ['repo', 'https://github.com/nostr-protocol/nostr'],
      ],
      createdAt: now,
    );
    expect((await publish(cDev, example))[2], isTrue);
    var m = await reader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], example.id);
    reader.send(['CLOSE', 'vivo']);

    // Minimal: only code, without optional tags.
    final minimum = Event.create(
      dev,
      kind: 1337,
      content: 'print("hola")',
      createdAt: now + 1,
    );
    expect((await publish(cDev, minimum))[2], isTrue);

    // Multi-license with reference, deps and repo as
    // NIP-34 coordinate with hint; self-report L beside
    // the l-language does not turn it into a label.
    final complete = Event.create(
      dev,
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
      createdAt: now + 2,
    );
    expect((await publish(cDev, complete))[2], isTrue);

    // Language with symbols: c++ is valid in lowercase.
    final cpp = Event.create(
      dev,
      kind: 1337,
      content: 'int main() { return 0; }',
      tags: [
        ['l', 'c++'],
        ['extension', 'cpp'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cDev, cpp))[2], isTrue);

    // Filter by language.
    var r = await reqUntilEose(reader, 'q-rust', {
      'kinds': [1337],
      '#l': ['rust'],
    });
    expect(r.events.map((e) => e['id']), [complete.id]);

    final invalid = <(String, String, List<List<String>>)>[
      ('content empty', '   ', []),
      (
        'l en mayúscula',
        'x',
        [
          ['l', 'Rust'],
        ],
      ),
      (
        'l con espacios',
        'x',
        [
          ['l', 'objective c'],
        ],
      ),
      (
        'l repetido',
        'x',
        [
          ['l', 'rust'],
          ['l', 'go'],
        ],
      ),
      (
        'name con ruta',
        'x',
        [
          ['name', 'src/main.rs'],
        ],
      ),
      (
        'extension con punto',
        'x',
        [
          ['extension', '.rs'],
        ],
      ),
      (
        'description repetida',
        'x',
        [
          ['description', 'uno'],
          ['description', 'dos'],
        ],
      ),
      (
        'runtime repetido',
        'x',
        [
          ['runtime', 'node v18'],
          ['runtime', 'node v20'],
        ],
      ),
      (
        'license no SPDX',
        'x',
        [
          ['license', 'MIT OR Apache'],
        ],
      ),
      (
        'license repetida',
        'x',
        [
          ['license', 'MIT'],
          ['license', 'MIT'],
        ],
      ),
      (
        'license referencia no http',
        'x',
        [
          ['license', 'MIT', 'ftp://ejemplo.org/mit'],
        ],
      ),
      (
        'dep vacío',
        'x',
        [
          ['dep', ''],
        ],
      ),
      (
        'dep repetido',
        'x',
        [
          ['dep', 'serde'],
          ['dep', 'serde'],
        ],
      ),
      (
        'repo ni URL ni coordenada',
        'x',
        [
          ['repo', 'mi-repo'],
        ],
      ),
      (
        'repo coordenada pubkey corta',
        'x',
        [
          ['repo', '30617:abcd:ndart'],
        ],
      ),
      (
        'repo hint http',
        'x',
        [
          ['repo', '30617:${dev.publicKey}:ndart', 'https://relay.ejemplo.org'],
        ],
      ),
      (
        'dos repo',
        'x',
        [
          ['repo', 'https://ejemplo.org/a'],
          ['repo', 'https://ejemplo.org/b'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(
        dev,
        kind: 1337,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cDev, ev);
      expect(ok[2], isFalse, reason: '$name: $ok');
      expect(ok[3], contains('NIP-C0'), reason: '$name: $ok');
      print('rejection $name: ${ok[3]}');
    }

    // Only the valid ones stored.
    r = await reqUntilEose(reader, 'q-todos', {
      'kinds': [1337],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      example.id,
      minimum.id,
      complete.id,
      cpp.id,
    });

    final info = await rt.info11();
    print(
      'supported_nips: ${info['supported_nips']} '
      'extensiones: ${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('C0'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
