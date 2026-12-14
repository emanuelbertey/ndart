/// Test NIP-15 por WebSocket: puesto 30017 en vivo,
/// producto 30018 (categorías t, filtro #t/#d), vidriera
/// 30019, subasta 30020, oferta 1021 y confirmación 1022;
/// edición del producto (mismo d) reemplaza. Rechazos sin
/// guardar: d != id, puesto sin zonas / zona repetida /
/// costo negativo, producto sin stall_id / precio negativo
/// / quantity fraccionaria / imagen no http / t repetida,
/// vidriera con merchant no hex64, subasta sin
/// starting_bid / duration 0, oferta sin e / monto no
/// entero, confirmación con un solo e / status inventado.
/// NIP-11 declara 15 (no 65/66).
import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-15: mercado puesto/producto/subasta', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final comerciante = ClavesNostr.generar();
    final cliente = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cComerciante = await rt.conectar();
    final cCliente = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [30017, 30018, 30019, 30020, 1021, 1022]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Future<Evento> enVivo(Evento ev, dynamic conn) async {
      expect((await publicar(conn, ev))[2], isTrue);
      final m = await lector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    final puesto = await enVivo(
        Evento.crear(comerciante,
            kind: 30017,
            content: jsonEncode({
              'id': 'puesto-mate',
              'name': 'Mates del sur',
              'description': 'Mates y bombillas',
              'currency': 'UYU',
              'shipping': [
                {
                  'id': 'uy',
                  'name': 'Uruguay',
                  'cost': 150,
                  'regions': ['Montevideo', 'Canelones']
                },
                {
                  'id': 'retiro',
                  'cost': 0,
                  'regions': ['Montevideo']
                }
              ]
            }),
            tags: [
              ['d', 'puesto-mate']
            ],
            createdAt: ahora),
        cComerciante);

    Map<String, dynamic> productoJson(num precio) => {
          'id': 'mate-1',
          'stall_id': 'puesto-mate',
          'name': 'Mate de calabaza',
          'images': ['https://example.com/mate.jpg'],
          'currency': 'UYU',
          'price': precio,
          'quantity': null,
          'specs': [
            ['material', 'calabaza']
          ],
          'shipping': [
            {'id': 'uy', 'cost': 20}
          ]
        };
    final producto = await enVivo(
        Evento.crear(comerciante,
            kind: 30018,
            content: jsonEncode(productoJson(900)),
            tags: [
              ['d', 'mate-1'],
              ['t', 'mate'],
              ['t', 'artesania'],
            ],
            createdAt: ahora + 1),
        cComerciante);

    final vidriera = await enVivo(
        Evento.crear(comerciante,
            kind: 30019,
            content: jsonEncode({
              'name': 'Mercado rioplatense',
              'ui': {'theme': 'claro', 'darkMode': false},
              'merchants': [comerciante.publica]
            }),
            tags: [
              ['d', 'mercado-1']
            ],
            createdAt: ahora + 2),
        cComerciante);

    final subasta = await enVivo(
        Evento.crear(comerciante,
            kind: 30020,
            content: jsonEncode({
              'id': 'mate-unico',
              'stall_id': 'puesto-mate',
              'name': 'Mate único firmado',
              'starting_bid': 10000,
              'start_date': ahora,
              'duration': 86400,
            }),
            tags: [
              ['d', 'mate-unico']
            ],
            createdAt: ahora + 3),
        cComerciante);

    final oferta = await enVivo(
        Evento.crear(cliente,
            kind: 1021,
            content: '12000',
            tags: [
              ['e', subasta.id]
            ],
            createdAt: ahora + 4),
        cCliente);

    final confirmacion = await enVivo(
        Evento.crear(comerciante,
            kind: 1022,
            content: jsonEncode({'status': 'winner'}),
            tags: [
              ['e', oferta.id],
              ['e', subasta.id],
            ],
            createdAt: ahora + 5),
        cComerciante);
    lector.enviar(['CLOSE', 'vivo']);

    // Editar el producto (mismo d, más nuevo) reemplaza.
    final productoV2 = Evento.crear(comerciante,
        kind: 30018,
        content: jsonEncode(productoJson(950)),
        tags: [
          ['d', 'mate-1'],
          ['t', 'mate'],
        ],
        createdAt: ahora + 6);
    expect((await publicar(cComerciante, productoV2))[2], isTrue);

    var r = await pedir(lector, 'por-t', {
      'kinds': [30018],
      '#t': ['mate']
    });
    expect(r.eventos.map((e) => e['id']), [productoV2.id]);
    r = await pedir(lector, 'por-d', {
      'kinds': [30017],
      '#d': ['puesto-mate']
    });
    expect(r.eventos.map((e) => e['id']), [puesto.id]);

    final invalidos = <(String, Evento)>[];
    var t = ahora + 10;
    void mal(String nombre, int kind, Object content, List<List<String>> tags) {
      invalidos.add((
        nombre,
        Evento.crear(comerciante,
            kind: kind,
            content: content is String ? content : jsonEncode(content),
            tags: tags,
            createdAt: t++)
      ));
    }

    mal('d distinto del id', 30017, {
      'id': 'otro',
      'name': 'X',
      'currency': 'UYU',
      'shipping': [
        {
          'id': 'uy',
          'cost': 1,
          'regions': ['UY']
        }
      ]
    }, [
      ['d', 'puesto-x']
    ]);
    mal('puesto sin zonas', 30017, {
      'id': 'p2',
      'name': 'X',
      'currency': 'UYU',
      'shipping': []
    }, [
      ['d', 'p2']
    ]);
    mal('zona repetida', 30017, {
      'id': 'p3',
      'name': 'X',
      'currency': 'UYU',
      'shipping': [
        {
          'id': 'uy',
          'cost': 1,
          'regions': ['UY']
        },
        {
          'id': 'uy',
          'cost': 2,
          'regions': ['UY']
        }
      ]
    }, [
      ['d', 'p3']
    ]);
    mal('costo negativo', 30017, {
      'id': 'p4',
      'name': 'X',
      'currency': 'UYU',
      'shipping': [
        {
          'id': 'uy',
          'cost': -1,
          'regions': ['UY']
        }
      ]
    }, [
      ['d', 'p4']
    ]);
    mal('producto sin stall_id', 30018, {
      'id': 'x1',
      'name': 'X',
      'currency': 'UYU',
      'price': 1
    }, [
      ['d', 'x1']
    ]);
    mal('precio negativo', 30018, {
      'id': 'x2',
      'stall_id': 'puesto-mate',
      'name': 'X',
      'currency': 'UYU',
      'price': -5
    }, [
      ['d', 'x2']
    ]);
    mal('quantity fraccionaria', 30018, {
      'id': 'x3',
      'stall_id': 'puesto-mate',
      'name': 'X',
      'currency': 'UYU',
      'price': 1,
      'quantity': 1.5
    }, [
      ['d', 'x3']
    ]);
    mal('imagen no http', 30018, {
      'id': 'x4',
      'stall_id': 'puesto-mate',
      'name': 'X',
      'currency': 'UYU',
      'price': 1,
      'images': ['ftp://example.com/x.jpg']
    }, [
      ['d', 'x4']
    ]);
    mal('categoría repetida', 30018, {
      'id': 'x5',
      'stall_id': 'puesto-mate',
      'name': 'X',
      'currency': 'UYU',
      'price': 1
    }, [
      ['d', 'x5'],
      ['t', 'mate'],
      ['t', 'mate'],
    ]);
    mal('merchant no hex64', 30019, {
      'merchants': ['no-es-pubkey']
    }, [
      ['d', 'mercado-x']
    ]);
    mal('subasta sin starting_bid', 30020, {
      'id': 's1',
      'stall_id': 'puesto-mate',
      'name': 'X'
    }, [
      ['d', 's1']
    ]);
    mal('duration cero', 30020, {
      'id': 's2',
      'stall_id': 'puesto-mate',
      'name': 'X',
      'starting_bid': 1,
      'duration': 0
    }, [
      ['d', 's2']
    ]);
    mal('oferta sin e', 1021, '500', []);
    mal('oferta monto no entero', 1021, '12.5', [
      ['e', subasta.id]
    ]);
    mal('confirmación un solo e', 1022, {
      'status': 'accepted'
    }, [
      ['e', oferta.id]
    ]);
    mal('status inventado', 1022, {
      'status': 'masomenos'
    }, [
      ['e', oferta.id],
      ['e', subasta.id],
    ]);
    mal('content no JSON', 30018, 'no json', [
      ['d', 'x6']
    ]);

    for (final (nombre, ev) in invalidos) {
      final ok = await publicar(cComerciante, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-15'), reason: nombre);
    }

    r = await pedir(lector, 'todo', {
      'kinds': [30017, 30018, 30019, 30020, 1021, 1022]
    });
    expect(
        r.eventos.map((e) => e['id']).toSet(),
        {
          puesto.id,
          productoV2.id,
          vidriera.id,
          subasta.id,
          oferta.id,
          confirmacion.id
        },
        reason: 'solo válidas, producto reemplazado (no $producto)');

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(15));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
