/// Test NIP-64 por WebSocket: ajedrez kind 64 con PGN en
/// content (ejemplos de la spec: `*`, `1. e4 *`, Fischer vs
/// Spassky con tag alt, base de dos partidas estilo lichess;
/// variante con NAG/glifo/comentarios, enroque con ceros y
/// promoción sin `=`), en vivo y por REQ. Rechazos sin
/// guardar: content vacío, sin marcador de resultado, jugada
/// que no es SAN, tag mal formado o repetido, Result que no
/// coincide o no es resultado, variante/comentario sin
/// cerrar, resultado dentro de variante, tag en medio de las
/// jugadas. NIP-11 declara 64 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

const _fischer = '[Event "F/S Return Match"]\n'
    '[Site "Belgrade, Serbia JUG"]\n'
    '[Date "1992.11.04"]\n'
    '[Round "29"]\n'
    '[White "Fischer, Robert J."]\n'
    '[Black "Spassky, Boris V."]\n'
    '[Result "1/2-1/2"]\n'
    '\n'
    '1. e4 e5 2. Nf3 Nc6 3. Bb5 {This opening is called the '
    'Ruy Lopez.} 3... a6\n'
    '4. Ba4 Nf6 5. O-O Be7 6. Re1 b5 7. Bb3 d6 8. c3 O-O '
    '9. h3 Nb8 10. d4 Nbd7\n'
    '11. c4 c6 12. cxb5 axb5 13. Nc3 Bb7 14. Bg5 b4 15. Nb1 '
    'h6 16. Bh4 c5 17. dxe5\n'
    'Nxe4 18. Bxe7 Qxe7 19. exd6 Qf6 20. Nbd2 Nxd6 21. Nc4 '
    'Nxc4 22. Bxc4 Nb6\n'
    '23. Ne5 Rae8 24. Bxf7+ Rxf7 25. Nxf7 Rxe1+ 26. Qxe1 '
    'Kxf7 27. Qe3 Qg5 28. Qxg5\n'
    'hxg5 29. b3 Ke6 30. a3 Kd6 31. axb4 cxb4 32. Ra5 Nd5 '
    '33. f3 Bc8 34. Kf2 Bf5\n'
    '35. Ra7 g6 36. Ra6+ Kc5 37. Ke1 Nf4 38. g3 Nxh3 39. Kd2 '
    'Kb5 40. Rd6 Kc5 41. Ra6\n'
    'Nf2 42. g4 Bd3 43. Re6 1/2-1/2';

const _baseLichess = '[Event "Hourly HyperBullet Arena"]\n'
    '[Site "https://lichess.org/wxx4GldJ"]\n'
    '[Date "2017.04.01"]\n'
    '[White "T_LUKE"]\n'
    '[Black "decidement"]\n'
    '[Result "1-0"]\n'
    '[WhiteElo "2047"]\n'
    '[BlackElo "1984"]\n'
    '[Variant "Standard"]\n'
    '[TimeControl "30+0"]\n'
    '[ECO "B00"]\n'
    '[Termination "Abandoned"]\n'
    '\n'
    '1. e4 1-0\n'
    '\n'
    '[Event "Hourly HyperBullet Arena"]\n'
    '[Site "https://lichess.org/rospUdSk"]\n'
    '[White "Bastel"]\n'
    '[Black "oslochess"]\n'
    '[Result "1-0"]\n'
    '[ECO "A01"]\n'
    '\n'
    '1. b3 d5 2. Bb2 c6 3. Nc3 Bf5 4. d4 Nf6 5. e3 Nbd7 '
    '6. f4 Bg6 7. Nf3 Bh5 8. Bd3 e6 9. O-O Be7 10. Qe1 O-O '
    '11. Ne5 Bg6 12. Nxg6 hxg6 13. e4 dxe4 14. Nxe4 Nxe4 '
    '15. Bxe4 Nf6 16. c4 Bd6 17. Bc2 Qc7 18. f5 Be7 '
    '19. fxe6 fxe6 20. Qxe6+ Kh8 21. Qh3+ Kg8 22. Bxg6 Qd7 '
    '23. Qe3 Bd6 24. Bf5 Qe7 25. Be6+ Kh8 26. Qh3+ Nh7 '
    '27. Bf5 Rf6 28. Qxh7# 1-0';

void main() {
  test('NIP-64: ajedrez kind 64 con PGN válido', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [64]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    final validos = <(String, String, List<List<String>>)>[
      ('desconocida de la spec', '*', []),
      ('una jugada de la spec', '1. e4 *', []),
      (
        'Fischer vs Spassky con alt',
        _fischer,
        [
          [
            'alt',
            'Fischer vs. Spassky in Belgrade on 1992-11-04 '
                '(F/S Return Match, Round 29)'
          ],
          ['t', 'ajedrez'],
        ]
      ),
      ('base de dos partidas lichess', _baseLichess, []),
      (
        'variante, NAG, glifo y comentarios',
        '[White "Ana"]\n[Black "Beto"]\n[Result "*"]\n\n'
            '1.e4! e5 ; apertura\n'
            '2. Nf3 (2. Bc4 Bc5 3. c3 Nf6) Nc6 \$1 3. Bb5 a6 *',
        []
      ),
      (
        'enroque con ceros y promoción sin igual',
        '1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5 4. 0-0 Nf6 '
            '5. d4 exd4 6. e5 d5 7. exf6 dxc4 8. fxg7 Rg8 '
            '9. gxh8Q 1-0',
        []
      ),
    ];
    final ids = <String>{};
    for (var i = 0; i < validos.length; i++) {
      final (nombre, pgn, tags) = validos[i];
      final ev = Evento.crear(i.isEven ? ana : beto,
          kind: 64, content: pgn, tags: tags, createdAt: ahora + i);
      final ok = await publicar(i.isEven ? cAna : cBeto, ev);
      expect(ok[2], isTrue, reason: '$nombre: $ok');
      final m = await cLector.siguiente();
      expect(m[0], 'EVENT', reason: nombre);
      expect(m[2]['id'], ev.id, reason: nombre);
      expect(m[2]['content'], pgn, reason: nombre);
      ids.add(ev.id);
      print('en vivo $nombre');
    }
    cLector.enviar(['CLOSE', 'vivo']);

    var r = await pedir(cLector, 'q1', {
      'kinds': [64]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), ids);
    r = await pedir(cLector, 'q2', {
      'kinds': [64],
      '#t': ['ajedrez']
    });
    expect(r.eventos, hasLength(1));
    expect(r.eventos.single['content'], _fischer);
    print('REQ kind 64: ${ids.length}; por #t ajedrez solo Fischer');

    final invalidos = <(String, String)>[
      ('content vacío', ''),
      ('solo espacios', '   \n '),
      ('sin marcador de resultado', '1. e4 e5 2. Nf3'),
      ('jugada que no es SAN', '1. e4 hola 2. Nf3 *'),
      ('casilla imposible', '1. e9 *'),
      ('pieza imposible', '1. Zz9 *'),
      ('tag sin comillas', '[White Fischer]\n\n1. e4 *'),
      ('tag sin cerrar', '[White "Fischer"\n\n1. e4 *'),
      ('tag repetido', '[White "Ana"]\n[White "Beto"]\n\n1. e4 *'),
      ('Result no coincide', '[Result "1-0"]\n\n1. e4 0-1'),
      ('Result no es resultado', '[Result "gané"]\n\n1. e4 *'),
      ('variante sin cerrar', '1. e4 (1. d4 d5 *'),
      ('comentario sin cerrar', '1. e4 {sin cerrar *'),
      ('resultado en variante', '1. e4 (1. d4 1-0) e5 *'),
      ('tag en medio de jugadas', '1. e4 [White "Ana"] e5 *'),
      ('tags sin partida', '[White "Ana"]\n[Black "Beto"]'),
      ('número de jugada cero', '0. e4 *'),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, pgn) = invalidos[i];
      final ev =
          Evento.crear(ana, kind: 64, content: pgn, createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-64'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q3', {
      'kinds': [64]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), ids);
    print('guardados solo los ${ids.length} válidos');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(64));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
