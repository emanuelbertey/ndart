/// Pool de isolates de verificación Schnorr: firma válida e
/// inválida en paralelo, cola acotada con rechazo, fallback
/// local tras cerrar, y orden de procesamiento en el relay
/// (duplicado, reemplazable y borrado no se adelantan aunque
/// las firmas terminen en cualquier orden).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/pool_verificacion.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

Evento _nota(ClavesNostr claves, String texto, {int? creado}) =>
    Evento.crear(claves, kind: 1, content: texto, createdAt: creado);

Evento _firmaMala(Evento e) => Evento(
    id: e.id,
    pubkey: e.pubkey,
    createdAt: e.createdAt,
    kind: e.kind,
    tags: e.tags,
    content: e.content,
    sig: '00' * 64);

void main() {
  test('pool verifica en paralelo y rechaza firma mala', () async {
    final pool = PoolVerificacion(trabajadores: 3, colaMax: 64);
    addTearDown(pool.cerrar);
    final claves = ClavesNostr.generar();
    final eventos = [for (var i = 0; i < 30; i++) _nota(claves, 'n$i')];
    final resultados = await Future.wait([
      for (final e in eventos) pool.verificar(e.pubkey, e.id, e.sig)!,
      pool.verificar(eventos[0].pubkey, eventos[0].id, '00' * 64)!,
    ]);
    expect(resultados.where((r) => r == ResultadoFirma.valida), hasLength(30));
    expect(resultados.last, ResultadoFirma.invalida);
    expect(pool.listos, 3);
    expect(pool.enVuelo, 0);
  });

  test('cola llena devuelve null sin encolar (backpressure)', () async {
    // 1 trabajador y cola 0: el segundo trabajo simultáneo no
    // entra, se rechaza al instante en vez de acumularse.
    final pool = PoolVerificacion(trabajadores: 1, colaMax: 0);
    addTearDown(pool.cerrar);
    final claves = ClavesNostr.generar();
    final e = _nota(claves, 'uno');
    final primero = pool.verificar(e.pubkey, e.id, e.sig);
    expect(primero, isNotNull);
    expect(pool.verificar(e.pubkey, e.id, e.sig), isNull);
    expect(await primero, ResultadoFirma.valida);
    // Liberado el cupo, el siguiente sí entra.
    expect(await pool.verificar(e.pubkey, e.id, e.sig), ResultadoFirma.valida);
  });

  test('desactivado y cerrado verifican local (fallback)', () async {
    final claves = ClavesNostr.generar();
    final e = _nota(claves, 'local');
    final apagado = PoolVerificacion(trabajadores: 0);
    expect(
        await apagado.verificar(e.pubkey, e.id, e.sig), ResultadoFirma.valida);
    expect(await apagado.verificar(e.pubkey, e.id, '00' * 64),
        ResultadoFirma.invalida);
    final pool = PoolVerificacion(trabajadores: 2);
    expect(await pool.verificar(e.pubkey, e.id, e.sig), ResultadoFirma.valida);
    await pool.cerrar();
    // Tras cerrar, verificar no cuelga ni acepta a ciegas:
    // cae a verificación local en este hilo.
    expect(await pool.verificar(e.pubkey, e.id, e.sig), ResultadoFirma.valida);
    expect(await pool.verificar(e.pubkey, e.id, '00' * 64),
        ResultadoFirma.invalida);
  });

  test('relay: orden, duplicado, reemplazable y borrado con pool', () async {
    final dir = await Directory.systemTemp.createTemp('relay_pool');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen, trabajadoresVerificacion: 3);
    await relay.escuchar(puerto: 0);
    addTearDown(() async {
      await relay.detener();
      almacen.cerrar();
      await dir.delete(recursive: true);
    });
    final c =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    final claves = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Ráfaga sin esperar OK: nota, su duplicado, firma mala,
    // perfil v1 y v2 (reemplazable) y borrado de la nota. Si el
    // procesamiento se adelantara al orden de llegada, el
    // duplicado podría ganar, v1 pisar a v2 o el borrado llegar
    // antes que la nota y resucitarla.
    final nota = _nota(claves, 'a borrar', creado: ahora);
    final perfilV1 = Evento.crear(claves,
        kind: 0, content: '{"name":"v1"}', createdAt: ahora);
    final perfilV2 = Evento.crear(claves,
        kind: 0, content: '{"name":"v2"}', createdAt: ahora + 10);
    final borrado = Evento.crear(claves,
        kind: 5,
        content: '',
        tags: [
          ['e', nota.id]
        ],
        createdAt: ahora + 20);
    for (final e in [
      nota,
      nota,
      _firmaMala(_nota(claves, 'mala')),
      perfilV1,
      perfilV2,
      borrado
    ]) {
      c.enviar(['EVENT', e.aJson()]);
    }
    final oks = [for (var i = 0; i < 6; i++) await c.siguiente()];
    // OK en orden de llegada, con el resultado de cada uno.
    expect(oks.map((o) => o[2]), [true, true, false, true, true, true]);
    expect(oks[1][3], contains('duplicate'));
    expect(oks[2][3], contains('firma Schnorr'));

    // Estado final: nota borrada, perfil v2.
    final notas = await pedir(c, 'notas', {
      'kinds': [1]
    });
    expect(notas.eventos, isEmpty);
    final perfil = await pedir(c, 'perfil', {
      'kinds': [0]
    });
    expect(perfil.eventos.single['content'], '{"name":"v2"}');
    await c.ws.close();
  });

  test('relay con pool desactivado sigue verificando', () async {
    final dir = await Directory.systemTemp.createTemp('relay_sin_pool');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen, trabajadoresVerificacion: 0);
    await relay.escuchar(puerto: 0);
    addTearDown(() async {
      await relay.detener();
      almacen.cerrar();
      await dir.delete(recursive: true);
    });
    final c =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    final claves = ClavesNostr.generar();
    expect((await publicar(c, _nota(claves, 'sin pool')))[2], isTrue);
    expect((await publicar(c, _firmaMala(_nota(claves, 'mala'))))[2], isFalse);
    await c.ws.close();
  });

  test('duplicado exacto no ocupa el pool; firma distinta sí verifica',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_dup');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    // 1 trabajador y cola 0: con el único verificador ocupado,
    // un EVENT que necesite firma se rechaza rate-limited.
    final relay =
        RelayNostr(almacen, trabajadoresVerificacion: 1, colaVerificacion: 0);
    await relay.escuchar(puerto: 0);
    addTearDown(() async {
      await relay.detener();
      almacen.cerrar();
      await dir.delete(recursive: true);
    });
    final c =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    final claves = ClavesNostr.generar();
    final nota = _nota(claves, 'ya guardada');
    expect((await publicar(c, nota))[2], isTrue);
    expect(almacen.yaGuardadoConFirma(nota.id, nota.sig), isTrue);
    expect(almacen.yaGuardadoConFirma(nota.id, '00' * 64), isFalse);

    // Ráfaga: evento nuevo (ocupa el verificador) y detrás el
    // duplicado exacto. El duplicado no necesita firma —ya
    // verificó al guardarse— así que entra a la cadena y da
    // duplicate en orden, sin rate-limited.
    c.enviar(['EVENT', _nota(claves, 'nueva').aJson()]);
    c.enviar(['EVENT', nota.aJson()]);
    final okNueva = await c.siguiente();
    final okDup = await c.siguiente();
    expect(okNueva[2], isTrue);
    expect(okDup[2], isTrue);
    expect(okDup[3], contains('duplicate'));

    // El mismo id con otra firma no usa el atajo: se verifica
    // y se rechaza.
    final okMala = await publicar(c, _firmaMala(nota));
    expect(okMala[2], isFalse);
    expect(okMala[3], contains('firma Schnorr'));
    await c.ws.close();
  });

  test('RPC NIP-86 verifica en el pool: cola llena da 429, no bloquea',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_rpc_pool');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final admin = ClavesNostr.generar();
    // 1 trabajador y cola 63: capacidad total 64 trabajos.
    final relay = RelayNostr(almacen,
        admins: {admin.publica},
        trabajadoresVerificacion: 1,
        colaVerificacion: 63);
    await relay.escuchar(puerto: 0);
    addTearDown(() async {
      await relay.detener();
      almacen.cerrar();
      await dir.delete(recursive: true);
    });

    // Token y cliente armados una sola vez: firmar y conectar
    // después de llenar la cola tardaba más que el drenaje.
    const cuerpo = '{"method":"supportedmethods","params":[]}';
    final token = Evento.crear(admin, kind: 27235, content: '', tags: [
      ['u', 'ws://127.0.0.1:${relay.puerto}'],
      ['method', 'POST'],
      ['payload', sha256.convert(utf8.encode(cuerpo)).toString()],
    ]);
    final autorizacion =
        'Nostr ${base64Encode(utf8.encode(jsonEncode(token.aJson())))}';
    final cliente = HttpClient();
    addTearDown(cliente.close);

    Future<HttpClientRequest> prepararRpc() async {
      final req =
          await cliente.postUrl(Uri.parse('http://127.0.0.1:${relay.puerto}/'));
      req.headers.contentType = ContentType('application', 'nostr+json+rpc');
      req.headers.set('authorization', autorizacion);
      req.write(cuerpo);
      return req;
    }

    Future<int> rpc() async {
      final resp = await (await prepararRpc()).close();
      await resp.drain<void>();
      return resp.statusCode;
    }

    // Token válido de admin: entra verificando en el pool.
    expect(await rpc(), 200);

    // Pedido ya escrito y sin cerrar: el relay espera el cuerpo
    // completo. Recién ahí se llena la cola (64 trabajos de
    // una en el único verificador) y se cierra el pedido, así el
    // 429 no depende de cuánto tarde firmar/conectar.
    // Ocupantes DISTINTOS firmados de antemano: repetir el
    // mismo evento pega en la cache de firmas verificadas y
    // la cola se drena al instante (en Windows el RPC llegaba
    // con la cola ya vacia y daba 200 en vez de 429). Cada
    // firma distinta cuesta Schnorr real en el unico
    // trabajador, asi la cola sigue llena cuando entra el RPC.
    final notas = [for (var i = 0; i < 64; i++) _nota(admin, 'ocupante-$i')];
    final reqSaturado = await prepararRpc();
    final ocupantes = [
      for (final nota in notas)
        relay.sesion.poolVerificacion.verificar(nota.pubkey, nota.id, nota.sig)!
    ];
    final respSaturada = await reqSaturado.close();
    await respSaturada.drain<void>();
    expect(respSaturada.statusCode, 429);
    expect(await Future.wait(ocupantes), everyElement(ResultadoFirma.valida));

    // Liberado el cupo, el mismo RPC vuelve a entrar.
    expect(await rpc(), 200);
  });
}
