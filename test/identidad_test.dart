/// Identidad del relay: genera, persiste 600, reabre la misma,
/// NIP-11 expone solo la pública. La privada no se imprime ni acá.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

void main() {
  test('genera, persiste, reabre igual y NIP-11 sin privada', () async {
    final dir = await Directory.systemTemp.createTemp('relay_identidad');
    final ruta = '${dir.path}/relay_identidad.key';

    final primera = RelayIdentity.loadOrCreate(ruta);
    expect(primera.publicKey, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(primera.npub, startsWith('npub1'));
    expect(primera.npub.length, 63);
    print('pública generada: ${primera.publicKey}');
    print('npub: ${primera.npub}');

    if (Platform.isWindows) {
      // Sin chmod POSIX: la identidad restringe con icacls
      // (sin herencia, solo usuario actual). Se verifica que
      // no quede acceso para Everyone ni para Users.
      final r = Process.runSync('icacls', [ruta]);
      expect(r.exitCode, 0);
      final acl = '${r.stdout}';
      print('icacls identidad: $acl');
      expect(acl.contains('Everyone'), isFalse);
      expect(acl.contains(r'BUILTIN\Users'), isFalse);
    } else {
      final modo = File(ruta).statSync().mode & 0x1ff;
      print('permisos archivo identidad: ${modo.toRadixString(8)}');
      expect(modo, 0x180, reason: '600 octal');
    }

    final segunda = RelayIdentity.loadOrCreate(ruta);
    expect(segunda.publicKey, primera.publicKey, reason: 'misma al reabrir');
    expect(segunda.npub, primera.npub);

    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen, identidad: segunda);
    await relay.escuchar(puerto: 0);
    final cliente = HttpClient();
    final pedido = await cliente.get('127.0.0.1', relay.puerto, '/');
    final respuesta = await pedido.close();
    final cuerpo = await respuesta.transform(utf8.decoder).join();
    print('NIP-11: $cuerpo');
    final info = jsonDecode(cuerpo) as Map;
    expect(info['pubkey'], primera.publicKey);
    expect(info['name'], 'ndart');
    expect(info['software'], 'spacebit');
    expect(info['version'], '0.0.1');
    final privada = File(ruta).readAsStringSync().trim();
    expect(cuerpo.contains(privada), isFalse,
        reason: 'la privada no aparece en NIP-11');

    cliente.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
