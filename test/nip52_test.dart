/// Test NIP-52 calendario por WebSocket: Ana publica evento
/// por hora 31923 (llega en vivo por `#D`), lo edita con el
/// mismo `d` y reemplaza; evento por fecha 31922 y otro solo
/// con `name` deprecado; calendario 31924 que los colecciona
/// por `#a`; evento de Beto pidiendo entrar a ese calendario;
/// RSVP 31925 accepted/declined consultados por `#a`/`#p`;
/// rechazos sin guardar (sin d/title, fechas irreales o end
/// no posterior, start/end no unix, D ausente/fuera/repetido,
/// tzid roto, geohash roto, participante roto/repetido, `a`
/// a kind equivocado/repetido, status/fb rotos, p de RSVP que
/// no es el autor); NIP-11 declara 52 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-52: calendario 31922/31923/31924 y RSVP 31925', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final caro = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCaro = await rt.conectar();
    final cLector = await rt.conectar();

    final inicio = ahora + 3600;
    final dia = inicio ~/ 86400;
    cLector.enviar([
      'REQ',
      'hoy',
      {
        'kinds': [31923],
        '#D': ['$dia']
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Event por hora con participantes, lugar y temas.
    List<List<String>> tagsHora(String titulo) => [
          ['d', 'asado-1'],
          ['title', titulo],
          ['summary', 'Asado de fin de año'],
          ['image', 'https://example.com/asado.png'],
          ['start', '$inicio'],
          ['end', '${inicio + 7200}'],
          ['D', '$dia'],
          if ((inicio + 7200) ~/ 86400 != dia)
            ['D', '${(inicio + 7200) ~/ 86400}'],
          ['start_tzid', 'America/Montevideo'],
          ['location', 'Casa de Ana'],
          ['g', '6g6c'],
          ['p', beto.publicKey, rt.url, 'invitado'],
          ['p', caro.publicKey, '', 'invitada'],
          ['t', 'asado'],
          ['r', 'https://example.com/asado'],
        ];
    final asado = Event.create(ana,
        kind: 31923,
        content: 'Traer ensalada',
        tags: tagsHora('Asado'),
        createdAt: ahora);
    expect((await publicar(cAna, asado))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], asado.id);
    print('en vivo por #D: $dia ${vivo[2]['tags']}');
    cLector.enviar(['CLOSE', 'hoy']);

    // 2) Edición con mismo d: reemplaza, no duplica.
    final asadoEditado = Event.create(ana,
        kind: 31923,
        content: 'Traer ensalada y pan',
        tags: tagsHora('Asado (editado)'),
        createdAt: ahora + 1);
    expect((await publicar(cAna, asadoEditado))[2], isTrue);
    var r = await pedir(cLector, 'q1', {
      'kinds': [31923],
      'authors': [ana.publicKey],
      '#d': ['asado-1']
    });
    expect(r.eventos.map((e) => e['id']), [asadoEditado.id]);
    print('reemplazo por d: 1 evento, el editado');

    // 3) Event por fecha y otro solo con name deprecado.
    final vacaciones = Event.create(ana,
        kind: 31922,
        content: 'Descanso',
        tags: [
          ['d', 'vacaciones'],
          ['title', 'Vacaciones'],
          ['start', '2026-12-24'],
          ['end', '2026-12-27'],
          ['location', 'Piriápolis'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, vacaciones))[2], isTrue);
    final cumple = Event.create(ana,
        kind: 31922,
        content: '',
        tags: [
          ['d', 'cumple'],
          ['name', 'Cumpleaños'],
          ['start', '2027-01-15'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, cumple))[2], isTrue);

    // 4) Calendario 31924 coleccionando ambos por coordenada.
    final coordAsado = '31923:${ana.publicKey}:asado-1';
    final coordVacaciones = '31922:${ana.publicKey}:vacaciones';
    final calendario = Event.create(ana,
        kind: 31924,
        content: 'Mi calendario',
        tags: [
          ['d', 'personal'],
          ['title', 'Personal'],
          ['a', coordAsado, rt.url],
          ['a', coordVacaciones],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAna, calendario))[2], isTrue);
    r = await pedir(cLector, 'q2', {
      'kinds': [31924],
      '#a': [coordAsado]
    });
    expect(r.eventos.map((e) => e['id']), [calendario.id]);
    print('calendario por #a: ${r.eventos.length}');

    // 5) Beto pide entrar al calendario de Ana con un a a 31924.
    final coordCalendario = '31924:${ana.publicKey}:personal';
    final partido = Event.create(beto,
        kind: 31922,
        content: 'Fútbol 5',
        tags: [
          ['d', 'partido'],
          ['title', 'Partido'],
          ['start', '2026-12-20'],
          ['a', coordCalendario],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cBeto, partido))[2], isTrue);
    r = await pedir(cLector, 'q3', {
      'kinds': [31922],
      '#a': [coordCalendario]
    });
    expect(r.eventos.map((e) => e['id']), [partido.id]);
    print('pedido de inclusión por #a: ${r.eventos.length}');

    // 6) RSVP: Beto acepta (con e y p al autor), Caro declina.
    final rsvpBeto = Event.create(beto,
        kind: 31925,
        content: 'Llevo postre',
        tags: [
          ['d', 'rsvp-asado'],
          ['a', coordAsado, rt.url],
          ['e', asadoEditado.id, rt.url],
          ['status', 'accepted'],
          ['fb', 'busy'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 6);
    expect((await publicar(cBeto, rsvpBeto))[2], isTrue);
    final rsvpCaro = Event.create(caro,
        kind: 31925,
        content: 'No puedo',
        tags: [
          ['d', 'rsvp-asado'],
          ['a', coordAsado],
          ['status', 'declined'],
        ],
        createdAt: ahora + 7);
    expect((await publicar(cCaro, rsvpCaro))[2], isTrue);
    r = await pedir(cLector, 'q4', {
      'kinds': [31925],
      '#a': [coordAsado]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {rsvpBeto.id, rsvpCaro.id});
    r = await pedir(cLector, 'q5', {
      'kinds': [31925],
      '#p': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [rsvpBeto.id]);
    print('RSVP por #a: 2, por #p autor: 1');

    // Rechazos: ninguno se guarda.
    List<List<String>> baseFecha() => [
          ['d', 'x'],
          ['title', 'X'],
          ['start', '2026-12-24'],
        ];
    List<List<String>> baseHora() => [
          ['d', 'x'],
          ['title', 'X'],
          ['start', '$inicio'],
          ['D', '$dia'],
        ];
    final invalidos = <(String, int, List<List<String>>)>[
      ('fecha sin d', 31922, baseFecha()..removeAt(0)),
      ('fecha sin title ni name', 31922, baseFecha()..removeAt(1)),
      ('title duplicado', 31922, baseFecha()..add(['title', 'Otro'])),
      ('start no ISO', 31922, baseFecha()..[2] = ['start', '24/12/2026']),
      ('start fecha irreal', 31922, baseFecha()..[2] = ['start', '2026-02-30']),
      ('end no posterior', 31922, baseFecha()..add(['end', '2026-12-24'])),
      (
        'image no http',
        31922,
        baseFecha()..add(['image', 'ftp://example.com/x.png'])
      ),
      ('geohash roto', 31922, baseFecha()..add(['g', 'ailo'])),
      ('participante roto', 31922, baseFecha()..add(['p', 'xyz'])),
      (
        'participante repetido',
        31922,
        baseFecha()
          ..add(['p', beto.publicKey])
          ..add(['p', beto.publicKey, '', 'otro rol'])
      ),
      ('a a evento, no calendario', 31922, baseFecha()..add(['a', coordAsado])),
      ('t con espacio', 31922, baseFecha()..add(['t', 'fin de año'])),
      ('r no http', 31922, baseFecha()..add(['r', 'example.com'])),
      ('hora sin start', 31923, baseHora()..removeAt(2)),
      ('start no unix', 31923, baseHora()..[2] = ['start', '2026-12-14T20:00']),
      ('end no posterior', 31923, baseHora()..add(['end', '$inicio'])),
      ('sin D', 31923, baseHora()..removeAt(3)),
      ('D no cubre inicio', 31923, baseHora()..[3] = ['D', '${dia + 1}']),
      ('D fuera de tramo', 31923, baseHora()..add(['D', '${dia + 30}'])),
      ('D repetido', 31923, baseHora()..add(['D', '$dia'])),
      (
        'tzid roto',
        31923,
        baseHora()..add(['start_tzid', 'America Montevideo'])
      ),
      (
        'calendario sin title',
        31924,
        [
          ['d', 'x'],
          ['a', coordAsado],
        ]
      ),
      (
        'calendario a a nota',
        31924,
        [
          ['d', 'x'],
          ['title', 'X'],
          ['a', '1:${ana.publicKey}:x'],
        ]
      ),
      (
        'calendario a repetido',
        31924,
        [
          ['d', 'x'],
          ['title', 'X'],
          ['a', coordAsado],
          ['a', coordAsado],
        ]
      ),
      (
        'calendario hint no ws',
        31924,
        [
          ['d', 'x'],
          ['title', 'X'],
          ['a', coordAsado, 'https://example.com'],
        ]
      ),
      (
        'rsvp sin a',
        31925,
        [
          ['d', 'x'],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp dos a',
        31925,
        [
          ['d', 'x'],
          ['a', coordAsado],
          ['a', coordVacaciones],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp a a calendario',
        31925,
        [
          ['d', 'x'],
          ['a', coordCalendario],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp sin status',
        31925,
        [
          ['d', 'x'],
          ['a', coordAsado],
        ]
      ),
      (
        'rsvp status roto',
        31925,
        [
          ['d', 'x'],
          ['a', coordAsado],
          ['status', 'maybe'],
        ]
      ),
      (
        'rsvp fb roto',
        31925,
        [
          ['d', 'x'],
          ['a', coordAsado],
          ['status', 'tentative'],
          ['fb', 'ocupado'],
        ]
      ),
      (
        'rsvp e roto',
        31925,
        [
          ['d', 'x'],
          ['a', coordAsado],
          ['e', 'xyz'],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp p no es autor',
        31925,
        [
          ['d', 'x'],
          ['a', coordAsado],
          ['status', 'accepted'],
          ['p', caro.publicKey],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: 'x', tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-52'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Lo válido sigue intacto tras los rechazos (el asado
    // original ya fue reemplazado por la edición).
    r = await pedir(cLector, 'q6', {
      'kinds': [31922, 31923, 31924, 31925]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      asadoEditado.id,
      vacaciones.id,
      cumple.id,
      calendario.id,
      partido.id,
      rsvpBeto.id,
      rsvpCaro.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(52));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
