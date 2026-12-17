/// Test NIP-75 objetivos de zap por WebSocket: Ana publica
/// un kind 9041 completo del ejemplo de la spec (relays,
/// amount, closed_at, image, summary, r, a a un artículo y
/// beneficiarios en tags zap NIP-57; llega en vivo), Beto
/// uno mínimo y un artículo 30023 que lo enlaza con tag
/// `goal`; se consulta por kind/autor. Rechazos sin guardar:
/// sin descripción, amount ausente/duplicado/cero/decimal/
/// con elementos de más, relays ausente/vacío/duplicado/
/// http/repetido, closed_at roto/duplicado, image rota/
/// duplicada, summary vacío/duplicado, r roto/repetido, a
/// no direccionable/roto/repetido, y tag goal roto/
/// repetido en un artículo; NIP-11 declara 75 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-75: objetivo completo, mínimo, goal en artículo', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'objetivos',
      {
        'kinds': [9041]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    final completo = Event.create(ana,
        kind: 9041,
        content: 'Gastos de viaje a Nostrasia',
        tags: [
          [
            'relays',
            'wss://alicerelay.example.com',
            'wss://bobrelay.example.com'
          ],
          ['amount', '210000'],
          ['closed_at', '${ahora + 86400}'],
          ['image', 'https://example.com/viaje.jpg'],
          ['summary', 'Pasaje y estadía'],
          ['r', 'https://example.com/campana'],
          ['a', '30023:${ana.publicKey}:viaje', 'wss://relay.example.com'],
          ['zap', ana.publicKey, 'wss://alicerelay.example.com', '2'],
          ['zap', beto.publicKey, 'wss://bobrelay.example.com', '1'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, completo))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], completo.id);
    print('en vivo objetivo 9041: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'objetivos']);

    // Mínimo de la spec: solo amount + relays.
    final minimo = Event.create(beto,
        kind: 9041,
        content: 'Meta mínima',
        tags: [
          ['relays', 'wss://relay.example.com'],
          ['amount', '1000'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cBeto, minimo))[2], isTrue);

    // Un direccionable enlaza el objetivo con tag goal.
    final articulo = Event.create(ana,
        kind: 30023,
        content: '# Viaje\n\nAyudanos a llegar.',
        tags: [
          ['d', 'viaje'],
          ['title', 'Viaje'],
          ['goal', completo.id, 'wss://alicerelay.example.com'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, articulo))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [9041]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id, minimo.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [9041],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id});
    print('filtros kind/autor y artículo con goal: OK');

    // Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['relays', 'wss://relay.example.com'],
          ['amount', '210000'],
        ];
    List<List<String>> sin(String nombre) => [
          for (final t in base())
            if (t[0] != nombre) t
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> reemplazando(String nombre, List<String> tag) => [
          for (final t in base())
            if (t[0] == nombre) tag else t
        ];

    final invalidos = <(String, String, List<List<String>>)>[
      ('sin descripción', '  ', base()),
      ('sin amount', 'meta', sin('amount')),
      ('amount duplicado', 'meta', con(['amount', '1000'])),
      ('amount cero', 'meta', reemplazando('amount', ['amount', '0'])),
      ('amount decimal', 'meta', reemplazando('amount', ['amount', '2.5'])),
      (
        'amount con elementos de más',
        'meta',
        reemplazando('amount', ['amount', '210000', 'sats'])
      ),
      ('sin relays', 'meta', sin('relays')),
      ('relays vacío', 'meta', reemplazando('relays', ['relays'])),
      ('relays duplicado', 'meta', con(['relays', 'wss://otro.example.com'])),
      (
        'relays http',
        'meta',
        reemplazando('relays', ['relays', 'https://relay.example.com'])
      ),
      (
        'relays repetido',
        'meta',
        reemplazando('relays',
            ['relays', 'wss://relay.example.com', 'wss://relay.example.com'])
      ),
      ('closed_at roto', 'meta', con(['closed_at', 'mañana'])),
      (
        'closed_at duplicado',
        'meta',
        [
          ...con(['closed_at', '${ahora + 100}']),
          ['closed_at', '${ahora + 200}']
        ]
      ),
      ('image rota', 'meta', con(['image', 'ftp://example.com/x.jpg'])),
      (
        'image duplicada',
        'meta',
        [
          ...con(['image', 'https://example.com/a.jpg']),
          ['image', 'https://example.com/b.jpg']
        ]
      ),
      ('summary vacío', 'meta', con(['summary', '  '])),
      (
        'summary duplicado',
        'meta',
        [
          ...con(['summary', 'a']),
          ['summary', 'b']
        ]
      ),
      ('r roto', 'meta', con(['r', 'no-es-url'])),
      (
        'r repetido',
        'meta',
        [
          ...con(['r', 'https://example.com/campana']),
          ['r', 'https://example.com/campana']
        ]
      ),
      ('a no direccionable', 'meta', con(['a', '1:${ana.publicKey}:x'])),
      ('a roto', 'meta', con(['a', 'sin-coordenada'])),
      (
        'a repetido',
        'meta',
        [
          ...con(['a', '30023:${ana.publicKey}:viaje']),
          ['a', '30023:${ana.publicKey}:viaje']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: 9041, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-75'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Tag goal roto/repetido en un direccionable tampoco pasa.
    final goalsRotos = <(String, List<List<String>>)>[
      (
        'goal id roto',
        [
          ['d', 'roto1'],
          ['title', 'Roto'],
          ['goal', 'xyz']
        ]
      ),
      (
        'goal hint roto',
        [
          ['d', 'roto2'],
          ['title', 'Roto'],
          ['goal', completo.id, 'https://relay.example.com']
        ]
      ),
      (
        'goal repetido',
        [
          ['d', 'roto3'],
          ['title', 'Roto'],
          ['goal', completo.id],
          ['goal', completo.id]
        ]
      ),
    ];
    for (var i = 0; i < goalsRotos.length; i++) {
      final (nombre, tags) = goalsRotos[i];
      final ev = Event.create(ana,
          kind: 30023,
          content: 'texto',
          tags: tags,
          createdAt: ahora + 200 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-75'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q3', {
      'kinds': [9041]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id, minimo.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [30023]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {articulo.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(75));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
