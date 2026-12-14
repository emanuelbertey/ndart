/// Test NIP-96 por WebSocket: la lista de servidores de
/// archivos HTTP kind 10096 con dos servidores en orden
/// de preferencia entra en vivo, reemplaza al editarla y
/// la vieja no pisa; se sirve por autor+kind con el orden
/// intacto. Helpers de cliente: well-known, parseo del
/// documento (con delegación de relay), URLs de bajada/
/// borrado/listado y respuesta de subida con nip94_event.
/// Rechazos sin guardar ni pisar la válida: sin `server`,
/// `server` ws(s)/sin host/con blancos/con credenciales/
/// con query/con fragmento, repetido exacto y disfrazado
/// (barra final, mayúsculas) y tag con elementos de más.
/// NIP-11 declara 96. El relay no es servidor de
/// archivos (deprecado a favor de B7): solo la lista.
import 'package:ndart/archivos_http.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-96: lista 10096 y helpers de servidor de archivos', () async {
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
        'kinds': [10096]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec ("Selecting a Server").
    final lista = Evento.crear(autor,
        kind: 10096,
        content: '',
        tags: [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'https://cdn.ejemplo.com'],
        ],
        createdAt: ahora);
    expect((await publicar(cAutor, lista))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], lista.id);
    expect(servidoresArchivosHttp(lista),
        ['https://archivos.ejemplo.com', 'https://cdn.ejemplo.com']);

    // Edición: reemplaza (10096 es reemplazable); la vieja
    // no pisa y la de otro autor convive.
    final lista2 = Evento.crear(autor,
        kind: 10096,
        content: '',
        tags: [
          ['server', 'https://cdn.ejemplo.com/api'],
          ['server', 'http://local.ejemplo.com:3000'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAutor, lista2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], lista2.id);
    final vieja = Evento.crear(autor,
        kind: 10096,
        content: '',
        tags: [
          ['server', 'https://viejo.ejemplo.com']
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAutor, vieja))[2], isTrue);
    cLector.enviar(['CLOSE', 'vivo']);
    final listaOtro = Evento.crear(otro,
        kind: 10096,
        content: '',
        tags: [
          ['server', 'https://otro.ejemplo.com']
        ],
        createdAt: ahora + 11);
    expect((await publicar(cOtro, listaOtro))[2], isTrue);

    var pedido = await pedir(cLector, 'lista', {
      'kinds': [10096],
      'authors': [autor.publica]
    });
    expect(pedido.eventos.map((e) => e['id']), [lista2.id]);
    expect(pedido.eventos.single['tags'], lista2.tags);
    pedido = await pedir(cLector, 'todas', {
      'kinds': [10096]
    });
    expect(
        pedido.eventos.map((e) => e['id']).toSet(), {lista2.id, listaOtro.id});
    print('96: lista 10096 en vivo, reemplaza y orden intacto');

    // Helpers: well-known y documento de la spec.
    expect(urlWellKnownNip96('https://archivos.ejemplo.com/'),
        'https://archivos.ejemplo.com/.well-known/nostr/nip96.json');
    expect(urlWellKnownNip96('wss://archivos.ejemplo.com'), isNull);
    final servidor = servidorArchivosHttpDesdeJson({
      'api_url': 'https://archivos.ejemplo.com/api',
      'download_url': 'https://cdn.ejemplo.com',
      'supported_nips': [96, 98],
      'tos_url': 'https://archivos.ejemplo.com/tos',
      'content_types': ['image/jpeg', 'video/*'],
      'plans': {
        'free': {
          'name': 'Free Tier',
          'is_nip98_required': true,
          'max_byte_size': 10485760,
          'file_expiration': [14, 90],
        }
      },
    })!;
    expect(servidor.esDelegacion, isFalse);
    expect(servidor.nipsSoportados, [96, 98]);
    expect(servidor.maxBytesPlanGratis, 10485760);
    expect(servidor.exigeNip98PlanGratis, isTrue);

    const hash =
        '719171db19525d9d08dd69cb716a18158a249b7b3b3ec4bbdec5698dca104b7b';
    // Bajada por download_url, borrado/listado por api_url.
    expect(urlDescargaNip96(servidor, hash, extension: 'png'),
        'https://cdn.ejemplo.com/$hash.png');
    expect(urlBorradoNip96(servidor, hash),
        'https://archivos.ejemplo.com/api/$hash');
    expect(urlListadoNip96(servidor, pagina: 2, cantidad: 20),
        'https://archivos.ejemplo.com/api?page=2&count=20');
    expect(urlDescargaNip96(servidor, 'no-es-hash'), isNull);
    expect(urlDescargaNip96(servidor, hash, extension: 'p ng'), isNull);

    // Sin download_url (o vacío) se baja de api_url.
    final simple = servidorArchivosHttpDesdeJson(
        {'api_url': 'https://a.ejemplo.com', 'download_url': ''})!;
    expect(urlDescargaNip96(simple, hash), 'https://a.ejemplo.com/$hash');

    // Delegación de relay: api_url vacío y nada más.
    final delegacion = servidorArchivosHttpDesdeJson({
      'api_url': '',
      'delegated_to_url': 'https://archivos.ejemplo.com',
    })!;
    expect(delegacion.esDelegacion, isTrue);
    expect(urlDescargaNip96(delegacion, hash), isNull);
    for (final malo in [
      {'download_url': 'https://cdn.ejemplo.com'}, // sin api_url
      {'api_url': 'wss://a.ejemplo.com'},
      {'api_url': ''}, // vacío sin delegar
      {
        'api_url': 'https://a.ejemplo.com',
        'delegated_to_url': 'https://b.ejemplo.com',
      },
      {
        'api_url': '',
        'delegated_to_url': 'https://b.ejemplo.com',
        'download_url': '',
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'supported_nips': ['96']
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'content_types': ['image']
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'plans': {
          'free': {'max_byte_size': -1}
        }
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'plans': {
          'free': {
            'file_expiration': [14]
          }
        }
      },
    ]) {
      expect(servidorArchivosHttpDesdeJson(malo), isNull, reason: '$malo');
    }
    print('96: well-known, delegación y URLs OK');

    // Respuesta de subida de la spec y sus rechazos.
    final subida = respuestaSubidaNip96DesdeJson({
      'status': 'success',
      'message': 'Upload successful.',
      'nip94_event': {
        'tags': [
          ['url', 'https://archivos.ejemplo.com/api/$hash.png'],
          ['ox', hash],
          ['x', hash],
          ['m', 'image/png'],
          ['size', '123456'],
        ],
        'content': '',
      },
    })!;
    expect(subida.exito, isTrue);
    expect(subida.hashOriginal, hash);
    expect(subida.hashGuardado, hash);
    expect(subida.mime, 'image/png');
    expect(subida.tamano, 123456);
    final error =
        respuestaSubidaNip96DesdeJson({'status': 'error', 'message': 'no'})!;
    expect(error.exito, isFalse);
    for (final mala in [
      {'status': 'success', 'message': 'ok'}, // sin nip94_event
      {
        'status': 'success',
        'message': 'ok',
        'nip94_event': {
          'tags': [
            ['ox', hash]
          ]
        },
      }, // sin url
      {
        'status': 'success',
        'message': 'ok',
        'nip94_event': {
          'tags': [
            ['url', 'https://a.ejemplo.com/$hash.png'],
            ['ox', 'corto'],
          ]
        },
      },
      {
        'status': 'success',
        'message': 'ok',
        'nip94_event': {
          'tags': [
            ['url', 'https://a.ejemplo.com/$hash.png'],
            ['ox', hash],
            ['x', 'corto'],
          ]
        },
      },
      {'status': 'processing', 'message': '...'},
    ]) {
      expect(respuestaSubidaNip96DesdeJson(mala), isNull, reason: '$mala');
    }
    print('96: respuesta de subida OK');

    final invalidos = <(String, List<List<String>>)>[
      ('sin server', []),
      (
        'server ws',
        [
          ['server', 'wss://archivos.ejemplo.com']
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
          ['server', 'https://archivos .ejemplo.com']
        ]
      ),
      (
        'server con credenciales',
        [
          ['server', 'https://user:pass@archivos.ejemplo.com']
        ]
      ),
      (
        'server con query',
        [
          ['server', 'https://archivos.ejemplo.com/?token=1']
        ]
      ),
      (
        'server con fragmento',
        [
          ['server', 'https://archivos.ejemplo.com/#x']
        ]
      ),
      (
        'server repetido',
        [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'https://archivos.ejemplo.com'],
        ]
      ),
      (
        'repetido con barra final',
        [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'https://archivos.ejemplo.com/'],
        ]
      ),
      (
        'repetido con mayúsculas',
        [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'HTTPS://ARCHIVOS.ejemplo.com'],
        ]
      ),
      (
        'server con elemento de más',
        [
          ['server', 'https://archivos.ejemplo.com', 'extra']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Evento.crear(autor,
          kind: 10096, content: '', tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAutor, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-96'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    pedido = await pedir(cLector, 'final', {
      'kinds': [10096],
      'authors': [autor.publica]
    });
    expect(pedido.eventos.map((e) => e['id']), [lista2.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(96));
  });
}
