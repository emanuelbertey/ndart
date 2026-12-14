/// Test NIP-16 por WebSocket/SQLite: tratamiento por rango de
/// kind (hoy texto en NIP-01, NIP-16 quedó fusionado ahí).
/// Regular 1000-9999 se guarda todo; reemplazable 0/3 y
/// 10000-19999 queda solo el más nuevo por (pubkey, kind), el
/// viejo que llega después no pisa y en empate de created_at
/// gana el id menor; efímero 20000-29999 se difunde en vivo
/// pero no se guarda. Otro autor con el mismo kind
/// reemplazable no se pisa. NIP-11 declara 16.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-16: regular, reemplazable y efímero por rango', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final lector = await rt.conectar();

    Future<Set<String>> ids(Map<String, dynamic> filtro) async {
      final r = await pedir(lector, 'q-${filtro.hashCode}', filtro);
      expect(r.eose[0], 'EOSE', reason: '$filtro -> ${r.eose}');
      return {for (final e in r.eventos) e['id'] as String};
    }

    // Regular (borde 9999 incluido): dos eventos, quedan los dos.
    final reg1 =
        Evento.crear(ana, kind: 9999, content: 'regular uno', createdAt: ahora);
    final reg2 = Evento.crear(ana,
        kind: 9999, content: 'regular dos', createdAt: ahora + 1);
    expect((await publicar(cAna, reg1))[2], isTrue);
    expect((await publicar(cAna, reg2))[2], isTrue);
    expect(
        await ids({
          'kinds': [9999],
          'authors': [ana.publica]
        }),
        {reg1.id, reg2.id});

    // Reemplazable (borde 10000): v2 pisa a v1; un v0 viejo que
    // llega después no resucita; Beto con el mismo kind convive.
    final v1 = Evento.crear(ana, kind: 10000, content: 'v1', createdAt: ahora);
    final v2 =
        Evento.crear(ana, kind: 10000, content: 'v2', createdAt: ahora + 10);
    final v0 = Evento.crear(ana,
        kind: 10000, content: 'v0 viejo', createdAt: ahora - 10);
    final deBeto =
        Evento.crear(beto, kind: 10000, content: 'de beto', createdAt: ahora);
    for (final e in [v1, v2, v0]) {
      expect((await publicar(cAna, e))[2], isTrue, reason: e.content);
    }
    expect((await publicar(cBeto, deBeto))[2], isTrue);
    expect(
        await ids({
          'kinds': [10000]
        }),
        {v2.id, deBeto.id});

    // Empate de created_at en reemplazable: queda el id menor.
    final empateA =
        Evento.crear(ana, kind: 19999, content: 'empate a', createdAt: ahora);
    final empateB =
        Evento.crear(ana, kind: 19999, content: 'empate b', createdAt: ahora);
    expect((await publicar(cAna, empateA))[2], isTrue);
    expect((await publicar(cAna, empateB))[2], isTrue);
    final menor =
        empateA.id.compareTo(empateB.id) < 0 ? empateA.id : empateB.id;
    expect(
        await ids({
          'kinds': [19999]
        }),
        {menor});

    // Efímero (bordes 20000 y 29999): llega en vivo al suscripto
    // pero un REQ posterior no lo trae de SQLite.
    lector.enviar([
      'REQ',
      'vivo16',
      {
        'kinds': [20000, 29999]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');
    for (final kind in [20000, 29999]) {
      final efimero = Evento.crear(ana,
          kind: kind, content: 'efímero $kind', createdAt: ahora);
      expect((await publicar(cAna, efimero))[2], isTrue);
      final enVivo = await lector.siguiente();
      expect(enVivo[0], 'EVENT');
      expect(enVivo[2]['id'], efimero.id);
      expect(
          await ids({
            'ids': [efimero.id]
          }),
          isEmpty,
          reason: 'kind $kind no debe guardarse');
    }
    lector.enviar(['CLOSE', 'vivo16']);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(16));
  });
}
