/// Portón NIP-29 de difusión (`portonGrupo`, resuelto una vez
/// por evento en vez de por cliente conectado,
/// banco/bench_porton_grupo.dart): la prueba por autenticados
/// tiene que dar lo mismo que la regla de siempre — privado
/// solo miembros, destinatario de 9000/9001 recibe su alta/baja,
/// metadata oculta solo miembros, grupo abierto o inexistente
/// para todos.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/grupo_nip29.dart';
import 'package:ndart/sesion.dart';
import 'package:test/test.dart';

String hex(String semilla) => semilla.codeUnits
    .fold(0, (a, c) => a * 31 + c)
    .toRadixString(16)
    .padLeft(64, '0');

void main() {
  test('portonGrupo: privado, destinatario 9000, oculto y abierto', () async {
    final dir = await Directory.systemTemp.createTemp('porton_grupo');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);
    final sesion = Sesion(almacen, trabajadoresVerificacion: 0);

    Evento ev(String id, int kind, List<List<String>> tags) => Evento(
          id: hex(id),
          pubkey: hex('admin'),
          createdAt: 1700000000,
          kind: kind,
          tags: tags,
          content: '',
          sig: hex('sig-$id') + hex('sig2-$id'),
        );

    // Grupo privado y oculto creado por admin (miembro).
    almacen.guardar(ev('crea', 9007, [
      ['h', 'club'],
      ['private'],
      ['hidden'],
    ]));
    final admin = {hex('admin')};
    final tercero = {hex('tercero')};
    const anonimo = <String>{};

    final mensaje = ev('msg', 9, [
      ['h', 'club'],
    ]);
    final porton = portonGrupo(sesion, mensaje);
    expect(porton(admin), isTrue);
    expect(porton(tercero), isFalse);
    expect(porton(anonimo), isFalse);
    expect(puedeLeerGrupo(sesion, mensaje, admin), isTrue);

    // Alta 9000: el destinatario la recibe aunque no sea miembro.
    final alta = ev('alta', 9000, [
      ['h', 'club'],
      ['p', hex('tercero')],
    ]);
    expect(portonGrupo(sesion, alta)(tercero), isTrue);
    expect(portonGrupo(sesion, alta)(anonimo), isFalse);

    // Metadata 39000 de grupo oculto: solo miembros.
    final metadata = ev('meta', 39000, [
      ['d', 'club'],
    ]);
    expect(portonGrupo(sesion, metadata)(admin), isTrue);
    expect(portonGrupo(sesion, metadata)(tercero), isFalse);

    // Sin h, con h inexistente y metadata sin d: para todos.
    for (final e in [
      ev('sin-h', 1, [
        ['t', 'tema'],
      ]),
      ev('h-falso', 1, [
        ['h', 'no-existe'],
      ]),
      ev('meta-sin-d', 39000, []),
    ]) {
      expect(portonGrupo(sesion, e)(anonimo), isTrue, reason: e.id);
    }
  });
}
