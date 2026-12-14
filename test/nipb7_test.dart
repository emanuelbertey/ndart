/// Test NIP-B7 por WebSocket: la lista Blossom kind
/// 10063 (BUD-03) con dos servidores en orden de
/// preferencia entra en vivo, reemplaza al editarla y la
/// vieja no pisa; se sirve por autor+kind con el orden de
/// tags intacto. Helpers de cliente: hash = última
/// aparición de 64 hex en la URL y URLs alternativas en
/// los servidores de la lista conservando la extensión.
/// Rechazos sin guardar ni pisar la válida: sin `server`,
/// `server` ws(s)/sin host/con blancos/con credenciales/
/// con query/con fragmento, repetido exacto y disfrazado
/// (barra final, mayúsculas) y tag con elementos de más.
/// NIP-11 declara B7 en extensiones (no 65/66).
import 'package:ndart/blossom.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-B7: lista Blossom 10063 y recuperación por hash', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final autor = ClavesNostr.generar();
    final otro = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAutor = await rt.conectar();
    final cOtro = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [10063]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec (BUD-03), con claves propias.
    final lista = Evento.crear(autor,
        kind: 10063,
        content: '',
        tags: [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'https://cdn.ejemplo.com'],
        ],
        createdAt: ahora);
    expect((await publicar(cAutor, lista))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], lista.id);
    expect(servidoresBlossom(lista),
        ['https://blossom.ejemplo.com', 'https://cdn.ejemplo.com']);

    // Edición: reemplaza (10063 es reemplazable); el orden
    // nuevo es la preferencia nueva y la vieja no pisa.
    final lista2 = Evento.crear(autor,
        kind: 10063,
        content: '',
        tags: [
          ['server', 'https://cdn.ejemplo.com'],
          ['server', 'https://blossom.ejemplo.com/base'],
          ['server', 'http://local.ejemplo.com:3000'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAutor, lista2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], lista2.id);
    final vieja = Evento.crear(autor,
        kind: 10063,
        content: '',
        tags: [
          ['server', 'https://viejo.ejemplo.com']
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAutor, vieja))[2], isTrue);
    cLector.enviar(['CLOSE', 'vivo']);

    // Lista de otro autor convive (una por autor).
    final listaOtro = Evento.crear(otro,
        kind: 10063,
        content: '',
        tags: [
          ['server', 'https://otro.ejemplo.com']
        ],
        createdAt: ahora + 11);
    expect((await publicar(cOtro, listaOtro))[2], isTrue);

    var pedido = await pedir(cLector, 'lista', {
      'kinds': [10063],
      'authors': [autor.publica]
    });
    expect(pedido.eventos.map((e) => e['id']), [lista2.id]);
    expect(pedido.eventos.single['tags'], lista2.tags);
    pedido = await pedir(cLector, 'todas', {
      'kinds': [10063]
    });
    expect(
        pedido.eventos.map((e) => e['id']).toSet(), {lista2.id, listaOtro.id});
    print('B7: lista 10063 en vivo, reemplaza y orden intacto');

    // Helpers BUD-03: última aparición de 64 hex y
    // alternativas en orden, con extensión y sin repetir.
    const hash =
        'b1674191a88ec5cdd733e4240a81803105dc412d6c6708d53ab94fc248f4f553';
    const otroHash =
        'ec4425ff5e9446080d2f70440188e3ca5d6da8713db7bdeef73d0ed54d9093f0';
    expect(hashBlossomDeUrl('https://cdn.ejemplo.com/$hash.pdf'), hash);
    expect(
        hashBlossomDeUrl(
            'https://cdn.ejemplo.com/user/$otroHash/media/$hash.pdf'),
        hash);
    expect(hashBlossomDeUrl('https://cdn.ejemplo.com/sin-hash'), isNull);
    expect(
        urlsBlossomAlternativas(
            'https://roto.ejemplo.com/$hash.png', servidoresBlossom(lista2)),
        [
          'https://cdn.ejemplo.com/$hash.png',
          'https://blossom.ejemplo.com/base/$hash.png',
          'http://local.ejemplo.com:3000/$hash.png',
        ]);
    expect(
        urlsBlossomAlternativas('https://roto.ejemplo.com/media/$hash', [
          'https://a.ejemplo.com/',
          'https://A.ejemplo.com',
          'no-es-url',
        ]),
        ['https://a.ejemplo.com/$hash']);
    expect(
        urlsBlossomAlternativas('https://roto.ejemplo.com/x', const []), isEmpty);
    print('B7: hash última aparición y URLs alternativas OK');

    final invalidos = <(String, List<List<String>>)>[
      ('sin server', []),
      (
        'server ws',
        [
          ['server', 'wss://blossom.ejemplo.com']
        ]
      ),
      (
        'server sin host',
        [
          ['server', 'https://']
        ]
      ),
      (
        'server con blancos',
        [
          ['server', 'https://blossom .ejemplo.com']
        ]
      ),
      (
        'server con credenciales',
        [
          ['server', 'https://user:pass@blossom.ejemplo.com']
        ]
      ),
      (
        'server con query',
        [
          ['server', 'https://blossom.ejemplo.com/?token=1']
        ]
      ),
      (
        'server con fragmento',
        [
          ['server', 'https://blossom.ejemplo.com/#x']
        ]
      ),
      (
        'server repetido',
        [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'https://blossom.ejemplo.com'],
        ]
      ),
      (
        'repetido con barra final',
        [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'https://blossom.ejemplo.com/'],
        ]
      ),
      (
        'repetido con mayúsculas',
        [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'HTTPS://BLOSSOM.ejemplo.com'],
        ]
      ),
      (
        'server con elemento de más',
        [
          ['server', 'https://blossom.ejemplo.com', 'extra']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Evento.crear(autor,
          kind: 10063, content: '', tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAutor, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-B7'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // Nada de lo rechazado pisó la lista válida.
    pedido = await pedir(cLector, 'final', {
      'kinds': [10063],
      'authors': [autor.publica]
    });
    expect(pedido.eventos.map((e) => e['id']), [lista2.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('B7'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
