/// Test NIP-A3 por WebSocket: destinos de pago `payto`
/// kind 10133. Ejemplo de la spec en vivo (bitcoin, nano
/// y tipo desconocido), tipos comunes (`lightning`,
/// `cashme`, `bip352`), mismo tipo con dos direcciones y
/// dirección con esquema propio (`bitcoincash:`); la
/// versión nueva reemplaza a la anterior (reemplazable
/// por autor) y un 10133 sin `payto` vacía la lista. El
/// tag también se valida en otro kind (una nota con
/// `payto` bien formado entra). Rechazos sin guardar ni
/// pisar la lista válida: tipo en mayúscula / con espacio
/// / que empieza con dígito / vacío, dirección vacía o
/// con espacios, tag con elementos de menos o de más y
/// par exacto repetido. NIP-11 declara A3 en extensiones
/// (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-A3: destinos de pago payto kind 10133', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [10133, 1]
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

    // Ejemplo de la spec, tal cual.
    final spec = await enVivo(
        Evento.crear(ana,
            kind: 10133,
            content: '',
            tags: [
              [
                'payto',
                'bitcoin',
                'bc1qxq66e0t8d7ugdecwnmv58e90tpry23nc84pg9k'
              ],
              [
                'payto',
                'nano',
                'nano_1dctqbmqxfppo9pswbm6kg9d4s4mbraqn8i4m7ob9gnzz91aurmuho48jx3c'
              ],
              ['payto', 'unknowntype', 'l7tbta5b9xze6ckkfc99uohzxd009b0r'],
            ],
            createdAt: ahora),
        cAna);

    // Tipos comunes, mismo tipo dos veces con direcciones
    // distintas y dirección con su esquema (bitcoincash:).
    final v2 = await enVivo(
        Evento.crear(ana,
            kind: 10133,
            content: '',
            tags: [
              ['payto', 'lightning', 'ana@ejemplo.com'],
              ['payto', 'cashme', r'$ana'],
              ['payto', 'bip352', 'sp1qejemplo'],
              ['payto', 'bitcoin', 'bc1qprimera'],
              ['payto', 'bitcoin', 'bc1qsegunda'],
              ['payto', 'bitcoincash', 'bitcoincash:qejemplo'],
            ],
            createdAt: ahora + 1),
        cAna);

    // Otro autor convive: el reemplazo es por autor.
    final deBeto = await enVivo(
        Evento.crear(beto,
            kind: 10133,
            content: '',
            tags: [
              ['payto', 'paypal', 'beto.ejemplo'],
            ],
            createdAt: ahora + 2),
        cBeto);

    // El tag se valida donde aparezca: nota con payto ok.
    final nota = await enVivo(
        Evento.crear(ana,
            kind: 1,
            content: 'Si quieren colaborar, acá va mi destino.',
            tags: [
              ['payto', 'lightning', 'ana@ejemplo.com'],
            ],
            createdAt: ahora + 3),
        cAna);
    lector.enviar(['CLOSE', 'vivo']);

    // Solo la última versión de Ana, no la de la spec.
    var r = await pedir(lector, 'ana', {
      'kinds': [10133],
      'authors': [ana.publica]
    });
    expect(r.eventos.map((e) => e['id']), [v2.id]);
    expect(r.eventos.single['tags'], hasLength(6));
    r = await pedir(lector, 'todos', {
      'kinds': [10133]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {v2.id, deBeto.id});
    expect(spec.id, isNot(v2.id));

    final invalidos = <(String, Evento)>[];
    var t = ahora + 10;
    void mal(String nombre, List<List<String>> tags, {int kind = 10133}) {
      invalidos.add((
        nombre,
        Evento.crear(ana, kind: kind, content: '', tags: tags, createdAt: t++)
      ));
    }

    mal('tipo en mayúscula', [
      ['payto', 'Bitcoin', 'bc1qejemplo']
    ]);
    mal('tipo con espacio', [
      ['payto', 'bit coin', 'bc1qejemplo']
    ]);
    mal('tipo empieza con dígito', [
      ['payto', '352bip', 'sp1qejemplo']
    ]);
    mal('tipo vacío', [
      ['payto', '', 'bc1qejemplo']
    ]);
    mal('dirección vacía', [
      ['payto', 'bitcoin', '']
    ]);
    mal('dirección con espacios', [
      ['payto', 'paypal', 'ana ejemplo']
    ]);
    mal('tag incompleto', [
      ['payto', 'bitcoin']
    ]);
    mal('tag con elementos de más', [
      ['payto', 'bitcoin', 'bc1qejemplo', 'extra']
    ]);
    mal('par exacto repetido', [
      ['payto', 'bitcoin', 'bc1qejemplo'],
      ['payto', 'bitcoin', 'bc1qejemplo'],
    ]);
    mal(
        'payto mal formado en nota',
        [
          ['payto', 'LIGHTNING', 'ana@ejemplo.com']
        ],
        kind: 1);

    for (final (nombre, ev) in invalidos) {
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-A3'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // Los rechazos no pisaron la lista válida de Ana.
    r = await pedir(lector, 'ana-sigue', {
      'kinds': [10133],
      'authors': [ana.publica]
    });
    expect(r.eventos.map((e) => e['id']), [v2.id]);

    // Vaciar: 10133 sin payto reemplaza y retira destinos.
    final vacia = Evento.crear(ana,
        kind: 10133, content: '', tags: [], createdAt: ahora + 30);
    expect((await publicar(cAna, vacia))[2], isTrue);
    r = await pedir(lector, 'ana-vacia', {
      'kinds': [10133],
      'authors': [ana.publica]
    });
    expect(r.eventos.map((e) => e['id']), [vacia.id]);
    expect(r.eventos.single['tags'], isEmpty);

    // La nota con payto quedó guardada.
    r = await pedir(lector, 'nota', {
      'kinds': [1],
      'authors': [ana.publica]
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('A3'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
