/// Test NIP-20 por WebSocket: resultados de comando (hoy texto
/// en NIP-01, NIP-20 quedó fusionado ahí, `final mandatory`).
/// Todo EVENT recibe OK con 4 parámetros: true con mensaje
/// vacío o `duplicate:`, false con prefijo máquina estandarizado
/// (`duplicate|pow|blocked|rate-limited|invalid|restricted|
/// mute|error`, más `auth-required` de NIP-42 y `unsupported`
/// en CLOSED) seguido de `: ` y texto humano. REQ rechazado
/// recibe CLOSED con el mismo formato. NIP-11 declara 20.
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

final _prefijo =
    RegExp(r'^(duplicate|pow|blocked|rate-limited|invalid|restricted|'
        r'mute|error|auth-required|unsupported): .+');

void _okRechazado(List<dynamic> ok, String id, String prefijo) {
  expect(ok, hasLength(4), reason: '$ok');
  expect(ok[0], 'OK');
  expect(ok[1], id);
  expect(ok[2], isFalse, reason: '$ok');
  expect(ok[3], startsWith('$prefijo: '), reason: '$ok');
  expect(_prefijo.hasMatch(ok[3] as String), isTrue, reason: '$ok');
}

void main() {
  test('NIP-20: OK aceptado, duplicado, inválido y mal formado', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final c = await rt.conectar();

    final nota = Event.create(ana, kind: 1, content: 'hola nip20');
    expect(await publicar(c, nota), ['OK', nota.id, true, '']);
    // Duplicado exacto: true igual, con prefijo duplicate:.
    final dup = await publicar(c, nota);
    expect(dup[2], isTrue, reason: '$dup');
    expect(dup[3], startsWith('duplicate: '), reason: '$dup');

    // Firma que no verifica: false invalid:.
    final otra = Event.create(ana, kind: 1, content: 'firma rota');
    final rota = otra.toJson();
    final sig = rota['sig'] as String;
    rota['sig'] = (sig[0] == '0' ? '1' : '0') + sig.substring(1);
    c.enviar(['EVENT', rota]);
    _okRechazado(await c.siguiente(), otra.id, 'invalid');

    // Mal formado con id: OK false invalid: (no NOTICE pelado).
    c.enviar([
      'EVENT',
      {'id': 'a' * 64, 'kind': 'uno'}
    ]);
    _okRechazado(await c.siguiente(), 'a' * 64, 'invalid');

    // Sin id no hay OK posible: NOTICE con prefijo error:.
    c.enviar([
      'EVENT',
      {'kind': 1}
    ]);
    final aviso = await c.siguiente();
    expect(aviso[0], 'NOTICE', reason: '$aviso');
    expect(aviso[1], startsWith('error: '), reason: '$aviso');

    // Protegido sin auth: desafío AUTH y OK auth-required:.
    final protegido = Event.create(ana, kind: 1, content: 'protegido', tags: [
      ['-']
    ]);
    c.enviar(['EVENT', protegido.toJson()]);
    final desafio = await c.siguiente();
    expect(desafio[0], 'AUTH', reason: '$desafio');
    _okRechazado(await c.siguiente(), protegido.id, 'auth-required');

    // Borrado por su autor y republicado: false blocked:.
    final borrado = Event.create(ana, kind: 5, content: '', tags: [
      ['e', nota.id]
    ]);
    expect((await publicar(c, borrado))[2], isTrue);
    _okRechazado(await publicar(c, nota), nota.id, 'blocked');

    // REQ rechazado: CLOSED con prefijo, no EOSE ni silencio.
    c.enviar([
      'REQ',
      'malo1',
      {
        '#xx': ['a']
      }
    ]);
    final cerrado1 = await c.siguiente();
    expect(cerrado1[0], 'CLOSED', reason: '$cerrado1');
    expect(cerrado1[1], 'malo1');
    expect(cerrado1[2], startsWith('unsupported: '), reason: '$cerrado1');
    c.enviar([
      'REQ',
      'malo2',
      {
        'kinds': ['uno']
      }
    ]);
    final cerrado2 = await c.siguiente();
    expect(cerrado2[0], 'CLOSED', reason: '$cerrado2');
    expect(cerrado2[2], startsWith('error: '), reason: '$cerrado2');

    final info = await rt.info11();
    expect(info['supported_nips'], contains(20));
  });

  test('NIP-20: sin PoW suficiente, false pow:', () async {
    final rt = await levantar(dificultadMinimaPow: 8);
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final c = await rt.conectar();
    // Primer dígito hex no cero => dificultad < 4 < 8, seguro.
    var i = 0;
    Event nota;
    do {
      nota = Event.create(ana, kind: 1, content: 'sin pow ${i++}');
    } while (nota.id.startsWith('0'));
    _okRechazado(await publicar(c, nota), nota.id, 'pow');
  });
}
