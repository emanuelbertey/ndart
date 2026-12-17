/// Test NIP-32 etiquetas kind 1985 por WebSocket: etiqueta de
/// nota (L/l + e/p, ejemplo licencia de la spec), tema #t sobre
/// pubkeys (ejemplo permies), objetivo r/a/t y ugc sin L, en
/// vivo por `#l`/`#L`; auto-reporte L/l en kind 1 filtrado por
/// `#l`; rechazos sin guardar (sin l, sin objetivo, l sin marca
/// o marca no declarada con L presente, e/p no hex64, a no
/// coordenada, r no URL, t vacío, L/l vacíos, auto-reporte con
/// marca ajena); NIP-11 declara 32 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-32: etiquetas kind 1985 y auto-reporte L/l', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate(); // autora etiquetada
    final beto = NostrKeys.generate(); // etiqueta
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    final nota = Event.create(ana,
        kind: 1, content: 'nota a etiquetar', createdAt: ahora);
    expect((await publicar(cAna, nota))[2], isTrue);

    // El lector escucha etiquetas MIT en vivo por #l.
    cLector.enviar([
      'REQ',
      'etiquetas',
      {
        'kinds': [1985],
        '#l': ['MIT']
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Licencia sobre la nota (ejemplo de la spec) + p de Ana.
    final licencia = Event.create(beto,
        kind: 1985,
        content: 'licencia MIT',
        tags: [
          ['L', 'license'],
          ['l', 'MIT', 'license'],
          ['e', nota.id, 'ws://127.0.0.1'],
          ['p', ana.publicKey, 'ws://127.0.0.1'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, licencia))[2], isTrue);
    var vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[1], 'etiquetas');
    expect(vivo[2]['id'], licencia.id);
    print('en vivo etiqueta licencia: ${vivo[2]['tags']}');
    cLector.enviar(['CLOSE', 'etiquetas']);

    // 2) Tema #t sobre pubkeys (ejemplo permies de la spec).
    final tema = Event.create(beto,
        kind: 1985,
        content: '',
        tags: [
          ['L', '#t'],
          ['l', 'permies', '#t'],
          ['p', ana.publicKey],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, tema))[2], isTrue);

    // 3) Objetivos r (URL), a (coordenada) y t (tema) en un 1985.
    final coord = '30023:${ana.publicKey}:mi-articulo';
    final varios = Event.create(beto,
        kind: 1985,
        content: '',
        tags: [
          ['L', 'com.example.ontology'],
          ['l', 'VI-hum', 'com.example.ontology'],
          ['r', 'https://example.com/recurso'],
          ['a', coord],
          ['t', 'nostr'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cBeto, varios))[2], isTrue);

    // 4) Sin L: ugc implícito, l sin marca se acepta.
    final ugc = Event.create(beto,
        kind: 1985,
        content: '',
        tags: [
          ['l', 'favorito'],
          ['e', nota.id],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cBeto, ugc))[2], isTrue);

    // 5) Auto-reporte: kind 1 con L/l (ejemplo ISO-639-1).
    final auto = Event.create(ana,
        kind: 1,
        content: 'Beautiful day in Milan!',
        tags: [
          ['L', 'ISO-639-1'],
          ['l', 'en', 'ISO-639-1'],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAna, auto))[2], isTrue);

    // Filtros guardados #L / #l / #e / #a / #r / #t.
    Future<List<String>> ids(Map<String, dynamic> filtro, String id) async {
      final r = await pedir(cLector, id, filtro);
      return [for (final e in r.eventos) e['id'] as String];
    }

    expect(
        await ids({
          'kinds': [1985],
          '#L': ['license']
        }, 'q-L'),
        [licencia.id]);
    expect(
        await ids({
          'kinds': [1985],
          '#l': ['permies']
        }, 'q-l'),
        [tema.id]);
    expect(
        await ids({
          'kinds': [1985],
          '#e': [nota.id]
        }, 'q-e'),
        containsAll([licencia.id, ugc.id]));
    expect(
        await ids({
          'kinds': [1985],
          '#a': [coord]
        }, 'q-a'),
        [varios.id]);
    expect(
        await ids({
          'kinds': [1985],
          '#r': ['https://example.com/recurso']
        }, 'q-r'),
        [varios.id]);
    expect(
        await ids({
          'kinds': [1985],
          '#t': ['nostr']
        }, 'q-t'),
        [varios.id]);
    expect(
        await ids({
          'kinds': [1],
          '#l': ['en']
        }, 'q-auto'),
        [auto.id]);
    print('filtros #L/#l/#e/#a/#r/#t + auto-reporte: OK');

    // Rechazos: OK false con NIP-32 y no se guardan.
    final invalidos = <(String, int, List<List<String>>)>[
      (
        '1985 sin l',
        1985,
        [
          ['L', 'license'],
          ['e', nota.id]
        ]
      ),
      (
        '1985 sin objetivo',
        1985,
        [
          ['L', 'license'],
          ['l', 'MIT', 'license']
        ]
      ),
      (
        'l sin marca con L',
        1985,
        [
          ['L', 'license'],
          ['l', 'MIT'],
          ['e', nota.id]
        ]
      ),
      (
        'marca no declarada',
        1985,
        [
          ['L', 'license'],
          ['l', 'MIT', 'otra'],
          ['e', nota.id]
        ]
      ),
      (
        'e no hex64',
        1985,
        [
          ['l', 'x'],
          ['e', 'xyz']
        ]
      ),
      (
        'p no hex64',
        1985,
        [
          ['l', 'x'],
          ['p', 'xyz']
        ]
      ),
      (
        'a no coordenada',
        1985,
        [
          ['l', 'x'],
          ['a', 'no-es-coord']
        ]
      ),
      (
        'r no URL',
        1985,
        [
          ['l', 'x'],
          ['r', 'example.com']
        ]
      ),
      (
        't vacío',
        1985,
        [
          ['l', 'x'],
          ['t', '']
        ]
      ),
      (
        'L vacío',
        1985,
        [
          ['L', ''],
          ['l', 'x'],
          ['e', nota.id]
        ]
      ),
      (
        'l vacío',
        1985,
        [
          ['l', ''],
          ['e', nota.id]
        ]
      ),
      (
        'auto-reporte marca ajena',
        1,
        [
          ['L', 'ISO-639-1'],
          ['l', 'en', 'ISO-3166-2']
        ]
      ),
    ];
    var t = ahora + 10;
    for (final (nombre, kind, tags) in invalidos) {
      final ev = Event.create(beto,
          kind: kind, content: nombre, tags: tags, createdAt: t++);
      final ok = await publicar(cBeto, ev);
      print('rechazo $nombre: $ok');
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-32'), reason: nombre);
    }
    final r = await pedir(cLector, 'q-todos', {
      'kinds': [1985],
      'authors': [beto.publicKey]
    });
    expect(r.eventos, hasLength(4),
        reason: 'solo las 4 etiquetas válidas quedaron guardadas');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(32));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
