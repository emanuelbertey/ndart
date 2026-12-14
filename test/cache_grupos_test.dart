/// Topes LRU del cache GLOBAL de grupos (banco/bench_cache_grupos.dart):
/// ids `h` falsos y conjuntos autenticados nuevos no pueden hacer
/// crecer la memoria sin límite —ni multiplicando sesiones, el
/// tope es único por almacén y escala con RELAY_RAM_MB— y
/// desalojar no rompe el estado real: el grupo privado se
/// reconstruye de SQLite al volver.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/grupo_nip29.dart';
import 'package:ndart/config_relay.dart';
import 'package:ndart/sesion.dart';
import 'package:test/test.dart';

String hexDe(String semilla) => semilla.codeUnits
    .fold(0, (a, b) => a * 31 + b)
    .toRadixString(16)
    .padLeft(64, '0')
    .substring(0, 64);

void main() {
  test('cacheGrupos y gruposOcultos quedan acotados y coherentes', () async {
    final dir = await Directory.systemTemp.createTemp('cache_grupos');
    addTearDown(() => dir.delete(recursive: true));
    // Presupuesto propio chico (grupos_mb=1): la inundación
    // supera los bytes y el LRU desaloja los más viejos.
    final config = ConfigRelay(cacheGruposMb: 1);
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db', config);
    // Cerrar antes de borrar: en Windows la SQLite abierta
    // bloquea el delete del temporal (errno 32). Los
    // addTearDown corren en orden inverso: este va despues
    // del delete registrado arriba y por eso corre antes.
    addTearDown(almacen.cerrar);
    final sesion =
        Sesion(almacen, trabajadoresVerificacion: 0, config: config);
    // Segunda sesión sobre el mismo almacén: comparte el cache
    // global, no tiene uno propio por conexión.
    final otra =
        Sesion(almacen, trabajadoresVerificacion: 0, config: config);
    expect(identical(otra.cacheGruposGlobal, sesion.cacheGruposGlobal),
        isTrue);
    final admin = hexDe('admin');
    almacen.guardar(Evento(
      id: hexDe('crear-grupo'),
      pubkey: admin,
      createdAt: 1700000000,
      kind: 9007,
      tags: const [
        ['h', 'club'],
        ['private'],
        ['hidden'],
      ],
      content: '',
      sig: hexDe('sig') + hexDe('sig2'),
    ));
    expect(estadoGrupo(sesion, 'club')?.privado, isTrue);
    expect(gruposOcultos(sesion, const {}).mensajes, {'club'});

    // Inundación de ids falsos (tag h de cualquier EVENT) y de
    // conjuntos autenticados (cada REQ de un usuario nuevo).
    for (var i = 0; i < 20000; i++) {
      // Alternando sesiones: el presupuesto global acota igual.
      expect(estadoGrupo(i.isEven ? sesion : otra, 'falso-$i'), isNull);
    }
    expect(sesion.cacheGrupos.bytes,
        lessThanOrEqualTo(config.bytesGrupos * 3 ~/ 4));
    expect(sesion.cacheGrupos.length, lessThan(20000));
    for (var i = 0; i < 5000; i++) {
      expect(gruposOcultos(otra, {hexDe('usuario-$i')}).mensajes, {'club'});
    }
    expect(sesion.cacheGruposGlobal.ocultos.bytes,
        lessThanOrEqualTo(config.bytesGrupos ~/ 4));

    // Tras el desalojo, el grupo real se reconstruye igual y el
    // miembro sigue viendo lo que el anónimo no.
    final club = estadoGrupo(sesion, 'club');
    expect(club?.privado, isTrue);
    expect(club?.miembros, contains(admin));
    expect(gruposOcultos(sesion, {admin}).mensajes, isEmpty);
    expect(gruposOcultos(sesion, const {}).mensajes, {'club'});
  });
}
