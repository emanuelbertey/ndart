/// Test NIP-33 por WebSocket: eventos direccionables
/// (kind 30000-39999, hoy texto en NIP-01) identificados por la
/// coordenada kind:pubkey:d. Solo queda la versión más nueva de
/// cada coordenada: otra `d`, otro autor u otro kind conviven;
/// una versión vieja que llega tarde no pisa ni se difunde; en
/// empate de created_at gana el id menor. Sin `d` y con `d`
/// vacío comparten coordenada, y con varios `d` manda el
/// primero. Filtros `#d`/`#a`, bordes del rango (30000 y 39999
/// direccionables, 40000 regular) y borrado por coordenada
/// NIP-09 con tumba. NIP-11 declara 33 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-33: direccionables por coordenada kind:pubkey:d', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    Event direccionable(NostrKeys quien, String contenido,
            {int kind = 32123,
            List<List<String>> tags = const [
              ['d', 'cosa']
            ],
            required int creado}) =>
        Event.create(quien,
            kind: kind, content: contenido, tags: tags, createdAt: creado);

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [32123]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // v1 y v2 de la misma coordenada: v2 reemplaza a v1.
    final v1 = direccionable(ana, 'v1', creado: ahora);
    expect((await publicar(cAna, v1))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], v1.id);
    final v2 = direccionable(ana, 'v2', creado: ahora + 10);
    expect((await publicar(cAna, v2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], v2.id);

    // Una vieja que llega tarde: OK duplicate, no se guarda ni
    // se difunde (el lector recibe primero la marca posterior).
    final vieja = direccionable(ana, 'vieja', creado: ahora + 5);
    final okVieja = await publicar(cAna, vieja);
    expect(okVieja[2], isTrue);
    expect(okVieja[3], contains('duplicate'));
    final marca = direccionable(ana, 'marca',
        tags: [
          ['d', 'marca']
        ],
        creado: ahora + 11);
    expect((await publicar(cAna, marca))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], marca.id,
        reason: 'la vieja no se difundió en vivo');

    // Otra d, otro autor con la misma d y otro kind con la
    // misma d: coordenadas distintas, conviven con v2.
    final otraD = direccionable(ana, 'otra',
        tags: [
          ['d', 'otra']
        ],
        creado: ahora + 12);
    final deBeto = direccionable(beto, 'de beto', creado: ahora + 13);
    final otroKind =
        direccionable(ana, 'otro kind', kind: 32124, creado: ahora + 14);
    expect((await publicar(cAna, otraD))[2], isTrue);
    expect((await publicar(cBeto, deBeto))[2], isTrue);
    expect((await publicar(cAna, otroKind))[2], isTrue);
    for (final e in [otraD, deBeto]) {
      expect((await cLector.siguiente())[2]['id'], e.id);
    }
    cLector.enviar(['CLOSE', 'vivo']);

    var r = await pedir(cLector, 'q1', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['cosa']
    });
    expect(r.eventos.map((e) => e['id']), [v2.id],
        reason: 'por #d solo queda la última versión');
    r = await pedir(cLector, 'q2', {
      'kinds': [32123, 32124],
      '#d': ['cosa']
    });
    expect(
        r.eventos.map((e) => e['id']).toSet(), {v2.id, deBeto.id, otroKind.id});

    // Empate de created_at: gana el id menor, llegue en el
    // orden que llegue.
    final candidatos = [
      for (var i = 0; i < 4; i++)
        direccionable(ana, 'empate $i',
            tags: [
              ['d', 'empate']
            ],
            creado: ahora + 20)
    ]..sort((a, b) => a.id.compareTo(b.id));
    final menor = candidatos.first;
    final mayor = candidatos.last;
    expect((await publicar(cAna, mayor))[2], isTrue);
    expect((await publicar(cAna, menor))[2], isTrue,
        reason: 'el id menor reemplaza en empate');
    final okMayor = await publicar(cAna, candidatos[1]);
    expect(okMayor[3], contains('duplicate'),
        reason: 'un id mayor en empate no pisa al menor');
    r = await pedir(cLector, 'q3', {
      'kinds': [32123],
      '#d': ['empate']
    });
    expect(r.eventos.map((e) => e['id']), [menor.id]);

    // Sin d y con d vacío: misma coordenada (d = '').
    final sinD = direccionable(ana, 'sin d', tags: [], creado: ahora + 30);
    final dVacio = direccionable(ana, 'd vacío',
        tags: [
          ['d', '']
        ],
        creado: ahora + 31);
    expect((await publicar(cAna, sinD))[2], isTrue);
    expect((await publicar(cAna, dVacio))[2], isTrue);
    r = await pedir(cLector, 'q4', {
      'kinds': [32123],
      'authors': [ana.publicKey]
    });
    final idsAna = r.eventos.map((e) => e['id']).toSet();
    expect(idsAna, contains(dVacio.id));
    expect(idsAna, isNot(contains(sinD.id)));

    // Varios d: la coordenada es el primero. Un evento con
    // d=segundo solo convive; uno nuevo con d=primero reemplaza
    // al de varios d sin tocar al de d=segundo.
    final variosD = direccionable(ana, 'varios',
        tags: [
          ['d', 'primero'],
          ['d', 'segundo']
        ],
        creado: ahora + 40);
    final soloSegundo = direccionable(ana, 'segundo solo',
        tags: [
          ['d', 'segundo']
        ],
        creado: ahora + 41);
    final nuevoPrimero = direccionable(ana, 'primero nuevo',
        tags: [
          ['d', 'primero']
        ],
        creado: ahora + 42);
    expect((await publicar(cAna, variosD))[2], isTrue);
    expect((await publicar(cAna, soloSegundo))[2], isTrue);
    expect((await publicar(cAna, nuevoPrimero))[2], isTrue);
    r = await pedir(cLector, 'q5', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['primero', 'segundo']
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {nuevoPrimero.id, soloSegundo.id});

    // Referencia por coordenada: nota con tag a a 32123:...:cosa,
    // filtrable por #a.
    final coordenada = '32123:${ana.publicKey}:cosa';
    final cita = Event.create(beto,
        kind: 1,
        content: 'miren esto',
        tags: [
          ['a', coordenada]
        ],
        createdAt: ahora + 50);
    expect((await publicar(cBeto, cita))[2], isTrue);
    r = await pedir(cLector, 'q6', {
      'kinds': [1],
      '#a': [coordenada]
    });
    expect(r.eventos.map((e) => e['id']), [cita.id]);

    // Bordes del rango: 30000 (follow set NIP-51) y 39999
    // reemplazan por coordenada; 40000 es regular y guarda
    // todas las versiones.
    for (final kind in [30000, 39999]) {
      final tags = kind == 30000
          ? [
              ['d', 'borde'],
              ['p', beto.publicKey]
            ]
          : [
              ['d', 'borde']
            ];
      final a = direccionable(ana, 'borde v1 $kind',
          kind: kind, tags: tags, creado: ahora + 60);
      final b = direccionable(ana, 'borde v2 $kind',
          kind: kind, tags: tags, creado: ahora + 61);
      expect((await publicar(cAna, a))[2], isTrue);
      expect((await publicar(cAna, b))[2], isTrue);
      r = await pedir(cLector, 'q$kind', {
        'kinds': [kind],
        '#d': ['borde']
      });
      expect(r.eventos.map((e) => e['id']), [b.id], reason: 'kind $kind');
    }
    final regular1 =
        direccionable(ana, 'regular v1', kind: 40000, creado: ahora + 62);
    final regular2 =
        direccionable(ana, 'regular v2', kind: 40000, creado: ahora + 63);
    expect((await publicar(cAna, regular1))[2], isTrue);
    expect((await publicar(cAna, regular2))[2], isTrue);
    r = await pedir(cLector, 'q7', {
      'kinds': [40000],
      '#d': ['cosa']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {regular1.id, regular2.id});

    // Deletion por coordenada (NIP-09): kind 5 con tag a borra
    // la versión vigente y deja tumba; re-publicar algo no más
    // nuevo que el borrado no resucita, uno más nuevo sí entra.
    final borrado = Event.create(ana,
        kind: 5,
        content: 'fuera',
        tags: [
          ['a', coordenada],
          ['k', '32123']
        ],
        createdAt: ahora + 70);
    expect((await publicar(cAna, borrado))[2], isTrue);
    r = await pedir(cLector, 'q8', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['cosa']
    });
    expect(r.eventos, isEmpty);
    final resucitaVieja = direccionable(ana, 'zombie', creado: ahora + 65);
    final okZombie = await publicar(cAna, resucitaVieja);
    expect(okZombie[2], isFalse);
    expect(okZombie[3], contains('borrado'));
    final renacida = direccionable(ana, 'renacida', creado: ahora + 71);
    expect((await publicar(cAna, renacida))[2], isTrue);
    r = await pedir(cLector, 'q9', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['cosa']
    });
    expect(r.eventos.map((e) => e['id']), [renacida.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(33));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
