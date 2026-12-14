/// Publicación propia NIP-65/66 gobernada por auto_push:
/// con false (default) no sale nada hacia la semilla local
/// aunque haya URL y semillas configuradas; con true llegan
/// a la semilla el 10002, el 30166 y el 10166 firmados por
/// la identidad del relay (firma válida, d/r = su URL), y
/// sin URL propia no publica. Config: [publicacion] del
/// TOML y entorno RELAY_AUTO_PUSH pisan al default apagado.
import 'dart:io';

import 'package:ndart/config_relay.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('config [publicacion]: default apagado, TOML y entorno', () async {
    expect(const ConfigRelay().autoPush, isFalse);
    final dir = await Directory.systemTemp.createTemp('pub_config');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/relay.toml');
    await f.writeAsString('''
[servidor]
url = "wss://relay.ejemplo.com"
[publicacion]
auto_push = true
relays = ["wss://relay.ejemplo.com", "no-es-url", "ws://127.0.0.1:7777"]
intervalo_segundos = 60
''');
    final (c, avisos) = ConfigRelay.cargar(ruta: f.path, entorno: {});
    expect(c.autoPush, isTrue);
    expect(c.relaysPublicacion,
        ['wss://relay.ejemplo.com', 'ws://127.0.0.1:7777']);
    expect(c.intervaloPublicacionSegundos, 60);
    expect(avisos.join(), contains('no-es-url'));
    final (apagado, _) = ConfigRelay.cargar(
        ruta: f.path, entorno: {'RELAY_AUTO_PUSH': 'false'});
    expect(apagado.autoPush, isFalse);
  });

  test('auto_push=false: nada sale; true: 10002/30166/10166 '
      'firmados llegan a la semilla', () async {
    final semilla = await levantar();
    addTearDown(semilla.cerrar);
    const urlPropia = 'wss://relay.ejemplo.com';

    // Apagado: URL y semilla configuradas, pero no publica.
    final apagado = await levantar(
        config: ConfigRelay(
            urlPublica: urlPropia,
            autoPush: false,
            relaysPublicacion: [semilla.url],
            intervaloPublicacionSegundos: 1));
    addTearDown(apagado.cerrar);
    expect(apagado.relay.publicacion.activa, isFalse);
    expect(apagado.relay.publicacion.eventosPropios(), isEmpty);
    expect(await apagado.relay.publicacion.publicarAhora(), 0);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final lectorSemilla = await semilla.conectar();
    var pedido = await pedir(lectorSemilla, 'q0', {
      'kinds': [10002, 30166, 10166],
      'authors': [apagado.identidad.publica],
    });
    expect(pedido.eventos, isEmpty);

    // Encendido: publica al arrancar hacia la semilla.
    final encendido = await levantar(
        config: ConfigRelay(
            urlPublica: urlPropia,
            autoPush: true,
            relaysPublicacion: [semilla.url],
            intervaloPublicacionSegundos: 3600));
    addTearDown(encendido.cerrar);
    expect(encendido.relay.publicacion.activa, isTrue);
    List<Map<String, dynamic>> eventos = const [];
    for (var i = 0; i < 50 && eventos.length < 3; i++) {
      pedido = await pedir(lectorSemilla, 'q$i', {
        'kinds': [10002, 30166, 10166],
        'authors': [encendido.identidad.publica],
      });
      eventos = pedido.eventos;
      if (eventos.length < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    expect(eventos.map((e) => e['kind']).toSet(), {10002, 30166, 10166});
    for (final crudo in eventos) {
      final e = Evento.desdeJson(crudo)!;
      expect(e.pubkey, encendido.identidad.publica);
      expect(e.validar(), isNull, reason: 'firma kind ${e.kind}');
    }
    final lista = eventos.singleWhere((e) => e['kind'] == 10002);
    expect(lista['tags'], [
      ['r', urlPropia]
    ]);
    final descubrimiento = eventos.singleWhere((e) => e['kind'] == 30166);
    final tags = (descubrimiento['tags'] as List).cast<List<dynamic>>();
    expect(tags.first, ['d', urlPropia]);
    expect(tags, contains(equals(['n', 'clearnet'])));
    expect(tags, contains(equals(['N', '65'])));
    expect(tags, contains(equals(['N', '66'])));
    final anuncio = eventos.singleWhere((e) => e['kind'] == 10166);
    expect((anuncio['tags'] as List).first, ['frequency', '3600']);
  });

  test('auto_push=true sin URL propia: no publica', () async {
    final semilla = await levantar();
    addTearDown(semilla.cerrar);
    final sinUrl = await levantar(
        config: ConfigRelay(
            autoPush: true,
            relaysPublicacion: [semilla.url],
            intervaloPublicacionSegundos: 1));
    addTearDown(sinUrl.cerrar);
    expect(sinUrl.relay.publicacion.activa, isFalse);
    expect(await sinUrl.relay.publicacion.publicarAhora(), 0);
  });
}
