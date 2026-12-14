/// Test NIP-03 por WebSocket: atestación OpenTimestamps
/// kind 1040. Se arma un `.ots` con la estructura real
/// del formato (magia, versión 1, digest sha256 = id
/// sellado, operaciones append/sha256 y atestación de
/// Bitcoin con altura): entra en vivo, se guarda y se
/// sirve por `#e`/`#k`. También entra con una pendiente
/// además de la de Bitcoin (sin pendientes es SHOULD) y
/// sin relay hint en el `e`. Rechazos sin guardar: sin
/// `e`/`k`, `e`/`k` duplicados, id no hex64, hint no
/// ws(s), `k` no decimal, content vacío/no base64/base64
/// no canónico, base64 que no es `.ots`, versión 2,
/// digest de otro evento, solo pendiente (sin Bitcoin),
/// altura 0, árbol truncado y bytes sobrantes. Un kind 1
/// con content base64 no lo toca este validador.
/// NIP-11 declara 3 (no 65/66).
import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

List<int> _varuint(int valor) {
  final bytes = <int>[];
  var v = valor;
  while (true) {
    final b = v & 0x7f;
    v >>= 7;
    if (v == 0) {
      bytes.add(b);
      return bytes;
    }
    bytes.add(b | 0x80);
  }
}

List<int> _varbytes(List<int> datos) => [..._varuint(datos.length), ...datos];

const _magia = [
  0x00, 0x4f, 0x70, 0x65, 0x6e, 0x54, 0x69, 0x6d, //
  0x65, 0x73, 0x74, 0x61, 0x6d, 0x70, 0x73, 0x00,
  0x00, 0x50, 0x72, 0x6f, 0x6f, 0x66, 0x00, 0xbf,
  0x89, 0xe2, 0xe8, 0x84, 0xe8, 0x92, 0x94,
];

List<int> _bitcoin(int altura) => [
      0x00,
      0x05,
      0x88,
      0x96,
      0x0d,
      0x73,
      0xd7,
      0x19,
      0x01,
      ..._varbytes(_varuint(altura)),
    ];

List<int> _pendiente(String uri) => [
      0x00,
      0x83,
      0xdf,
      0xe3,
      0x0d,
      0x2e,
      0xf9,
      0x0c,
      0x8e,
      ..._varbytes(_varbytes(utf8.encode(uri))),
    ];

/// `.ots` completo que sella [id]: append de 32 bytes,
/// sha256 y el árbol dado (por defecto, Bitcoin 810391).
String ots(String id, {List<int>? arbol, int version = 1, List<int>? digest}) {
  final bytes = <int>[
    ..._magia,
    ..._varuint(version),
    0x08,
    ...(digest ?? hexABytes(id)),
    ...(arbol ??
        [
          0xf0, ..._varbytes(List.filled(32, 0xab)), // append
          0x08, // sha256
          ..._bitcoin(810391),
        ]),
  ];
  return base64Encode(bytes);
}

void main() {
  test('NIP-03: atestación OpenTimestamps kind 1040', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // El evento sellado: una nota común de Ana.
    final nota = Evento.crear(ana,
        kind: 1,
        content: 'esto existía en el bloque 810391',
        tags: [],
        createdAt: ahora);
    expect((await publicar(cAna, nota))[2], isTrue);

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1040]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Future<Evento> enVivo(Evento ev, dynamic conn) async {
      expect((await publicar(conn, ev))[2], isTrue, reason: ev.content);
      final m = await lector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Forma de la spec: e con relay hint, k y .ots.
    final sello = await enVivo(
        Evento.crear(beto,
            kind: 1040,
            content: ots(nota.id),
            tags: [
              ['e', nota.id, 'wss://relay.example'],
              ['k', '1'],
            ],
            createdAt: ahora + 1),
        cBeto);

    // Sin relay hint y con pendiente además de Bitcoin:
    // el SHOULD de la spec no bloquea.
    final conPendiente = await enVivo(
        Evento.crear(ana,
            kind: 1040,
            content: ots(nota.id, arbol: [
              0xff,
              ..._pendiente('https://alice.btc.calendar.opentimestamps.org'),
              ..._bitcoin(810391),
            ]),
            tags: [
              ['e', nota.id],
              ['k', '1'],
            ],
            createdAt: ahora + 2),
        cAna);
    lector.enviar(['CLOSE', 'vivo']);

    // Se sirve por #e (sellos de un evento) y por #k.
    var r = await pedir(lector, 'por-e', {
      'kinds': [1040],
      '#e': [nota.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {sello.id, conPendiente.id});
    r = await pedir(lector, 'por-k', {
      'kinds': [1040],
      '#k': ['1']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {sello.id, conPendiente.id});

    final bueno = ots(nota.id);
    final invalidos = <(String, String, List<List<String>>)>[
      (
        'sin e',
        bueno,
        [
          ['k', '1']
        ]
      ),
      (
        'sin k',
        bueno,
        [
          ['e', nota.id]
        ]
      ),
      (
        'e duplicado',
        bueno,
        [
          ['e', nota.id],
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'k duplicado',
        bueno,
        [
          ['e', nota.id],
          ['k', '1'],
          ['k', '1']
        ]
      ),
      (
        'id no hex64',
        bueno,
        [
          ['e', 'xyz'],
          ['k', '1']
        ]
      ),
      (
        'hint no ws',
        bueno,
        [
          ['e', nota.id, 'https://relay.example'],
          ['k', '1']
        ]
      ),
      (
        'k no decimal',
        bueno,
        [
          ['e', nota.id],
          ['k', 'uno']
        ]
      ),
      (
        'k con cero de más',
        bueno,
        [
          ['e', nota.id],
          ['k', '01']
        ]
      ),
      (
        'content vacío',
        '',
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'no base64',
        'esto no es base64!!',
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'base64 no canónico',
        '$bueno\n',
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'base64 que no es .ots',
        base64Encode(utf8.encode('hola')),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'versión 2',
        ots(nota.id, version: 2),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'digest de otro evento',
        ots(nota.id, digest: hexABytes(sello.id)),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'solo pendiente',
        ots(nota.id,
            arbol: _pendiente('https://alice.btc.calendar.opentimestamps.org')),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'altura 0',
        ots(nota.id, arbol: _bitcoin(0)),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'árbol truncado',
        base64Encode(base64Decode(bueno).sublist(0, 70)),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
      (
        'bytes sobrantes',
        base64Encode([...base64Decode(bueno), 0x00]),
        [
          ['e', nota.id],
          ['k', '1']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Evento.crear(ana,
          kind: 1040, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-03'), reason: nombre);
    }

    // Un kind 1 con content base64 no es asunto de NIP-03.
    final notaB64 = Evento.crear(ana,
        kind: 1, content: bueno, tags: [], createdAt: ahora + 40);
    expect((await publicar(cAna, notaB64))[2], isTrue);

    // Guardados solo los dos sellos válidos.
    r = await pedir(lector, 'final', {
      'kinds': [1040]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {sello.id, conPendiente.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(3));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
