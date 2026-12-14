/// Test NIP-12 por WebSocket: consultas por tag genérico
/// `#<una letra>` (minúscula o mayúscula) sobre lo guardado en
/// SQLite y en difusión en vivo. OR entre valores de una misma
/// letra, AND entre letras distintas, valor exacto (no prefijo,
/// sensible a mayúsculas), lista vacía no matchea nada, un tag
/// de varias letras no se indexa como `#t` y un filtro `#xx` o
/// `#1` se rechaza con CLOSED `unsupported:` en vez de
/// ignorarse (matchearía todo). COUNT usa la misma semántica.
/// NIP-11 declara 12 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-12: filtro #<letra> guardado, en vivo y COUNT', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    // Ana: varias letras, mayúscula incluida, tag de varias
    // letras y tag sin valor (no debe matchear ningún #x).
    final deAna = Evento.crear(ana,
        kind: 1,
        content: 'nota con tags genéricos',
        tags: [
          ['x', 'abc123', 'extra'],
          ['g', 'u4pruy'],
          ['Z', 'Mayuscula'],
          ['t', 'nostr'],
          ['tema', 'nostr'],
          ['y'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, deAna))[2], isTrue);
    // Beto: comparte #x, difiere en #g, sin #Z.
    final deBeto = Evento.crear(beto,
        kind: 1,
        content: 'otra nota',
        tags: [
          ['x', 'abc123'],
          ['g', 'ezjmg'],
          ['t', 'mate'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cBeto, deBeto))[2], isTrue);

    Future<Set<String>> ids(Map<String, dynamic> filtro) async {
      final r = await pedir(cLector, 'q-${filtro.hashCode}', filtro);
      expect(r.eose[0], 'EOSE', reason: '$filtro -> ${r.eose}');
      return {for (final e in r.eventos) e['id'] as String};
    }

    // Una letra cualquiera, no solo e/p/t: #x y #g.
    expect(
        await ids({
          '#x': ['abc123']
        }),
        {deAna.id, deBeto.id});
    expect(
        await ids({
          '#g': ['u4pruy']
        }),
        {deAna.id});
    // Mayúscula es otra letra y el valor es sensible a caso.
    expect(
        await ids({
          '#Z': ['Mayuscula']
        }),
        {deAna.id});
    expect(
        await ids({
          '#Z': ['mayuscula']
        }),
        isEmpty);
    expect(
        await ids({
          '#z': ['Mayuscula']
        }),
        isEmpty);
    // OR entre valores de la misma letra.
    expect(
        await ids({
          '#t': ['nostr', 'mate']
        }),
        {deAna.id, deBeto.id});
    // AND entre letras distintas.
    expect(
        await ids({
          '#x': ['abc123'],
          '#g': ['ezjmg']
        }),
        {deBeto.id});
    expect(
        await ids({
          '#x': ['abc123'],
          '#g': ['no-esta']
        }),
        isEmpty);
    // Valor exacto: prefijo no alcanza; lista vacía, nada.
    expect(
        await ids({
          '#x': ['abc']
        }),
        isEmpty);
    expect(await ids({'#x': <String>[]}), isEmpty);
    // El tag ['y'] sin valor y ['tema', ...] no se indexan.
    expect(
        await ids({
          '#y': ['nostr']
        }),
        isEmpty);
    print('filtros #x/#g/#Z/#t OR+AND exactos: OK');

    // COUNT (NIP-45) con la misma semántica de tag genérico.
    cLector.enviar([
      'COUNT',
      'conteo',
      {
        '#x': ['abc123'],
        '#t': ['nostr', 'mate']
      }
    ]);
    final conteo = await cLector.siguiente();
    expect(conteo[0], 'COUNT');
    expect((conteo[2] as Map)['count'], 2);

    // Filtro que no es #<una letra>: CLOSED unsupported, no se
    // ignora en silencio devolviendo todo.
    for (final clave in ['#tema', '#1', '#']) {
      final r = await pedir(cLector, 'malo-$clave', {
        clave: ['nostr']
      });
      expect(r.eose[0], 'CLOSED', reason: '$clave -> ${r.eose}');
      expect(r.eose[2], contains('unsupported'));
      expect(r.eventos, isEmpty);
    }
    print('rechazo #tema/#1/# con CLOSED unsupported: OK');

    // En vivo: solo llega lo que cumple todas las letras.
    cLector.enviar([
      'REQ',
      'vivo',
      {
        '#x': ['abc123'],
        '#g': ['u4pruy']
      }
    ]);
    // Primero lo guardado que cumple (deAna), después EOSE.
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], deAna.id);
    expect((await cLector.siguiente())[0], 'EOSE');

    final noCumple = Evento.crear(beto,
        kind: 1,
        content: 'x sí, g no',
        tags: [
          ['x', 'abc123'],
          ['g', 'ezjmg'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cBeto, noCumple))[2], isTrue);
    final cumple = Evento.crear(ana,
        kind: 1,
        content: 'x y g sí',
        tags: [
          ['x', 'abc123'],
          ['g', 'u4pruy'],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cAna, cumple))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], cumple.id,
        reason: 'el que no cumple #g no debió difundirse');
    cLector.enviar(['CLOSE', 'vivo']);
    print('difusión en vivo #x+#g: OK');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(12));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
