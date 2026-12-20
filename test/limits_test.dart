/// Límites propios: mensaje gigante, suscripciones, filtros y
/// limit se rechazan/acotan sin tumbar al relay (banco/limites.py
/// mide lo mismo con usuarios Python).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/limits.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('consultar acota a maxLimit aunque no pidan limit', () async {
    final dir = await Directory.systemTemp.createTemp('relay_limites');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    for (var i = 0; i < maxLimit + 5; i++) {
      almacen.save(Event(
        id: i.toRadixString(16).padLeft(64, '0'),
        pubkey: 'a' * 64,
        createdAt: 1700000000 + i,
        kind: 1,
        tags: const [],
        content: 'evento $i',
        sig: 'b' * 128,
      ));
    }
    expect(
        almacen.query([
          Filter({
            'kinds': [1]
          })
        ]).length,
        maxLimit);
    expect(
        almacen.query([
          Filter({
            'kinds': [1],
            'limit': 99999
          })
        ]).length,
        maxLimit);
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('abuso por WS rechazado y relay sano', () async {
    final dir = await Directory.systemTemp.createTemp('relay_limites_ws');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final cliente = ClienteWs(ws);
    final claves = NostrKeys.generate();

    // Mensaje gigante: NOTICE sin parsear ni guardar.
    final grande = Event.create(claves, kind: 1, content: 'x' * 200000);
    cliente.enviar(['EVENT', grande.toJson()]);
    final rGrande = await cliente.siguiente();
    expect(rGrande[0], 'NOTICE');
    expect(almacen.totalCount, 0);

    // Demasiados tags: OK falso antes de verificar firma.
    final muchosTags = Event.create(claves, kind: 1, content: 'tags', tags: [
      for (var i = 0; i <= maxTags; i++) ['t', 'v$i']
    ]);
    cliente.enviar(['EVENT', muchosTags.toJson()]);
    final rTags = await cliente.siguiente();
    expect(rTags[0], 'OK');
    expect(rTags[2], isFalse);
    expect(rTags[3], contains('tags'));

    // Filter mal tipado y REQ con demasiados filtros: CLOSED.
    cliente.enviar([
      'REQ',
      'malo',
      {
        'kinds': ['x']
      }
    ]);
    expect((await cliente.siguiente())[0], 'CLOSED');
    cliente.enviar([
      'REQ',
      'muchos',
      for (var i = 0; i <= maxFilters; i++)
        {
          'kinds': [1]
        },
    ]);
    expect((await cliente.siguiente())[0], 'CLOSED');
    cliente.enviar([
      'REQ',
      'valores',
      {
        'authors': [for (var i = 0; i <= maxFilterValues; i++) '$i']
      }
    ]);
    expect((await cliente.siguiente())[0], 'CLOSED');

    // Suscripciones: entran maxSubscriptions, la siguiente CLOSED;
    // re-usar un id existente sigue permitido.
    for (var i = 0; i < maxSubscriptions; i++) {
      cliente.enviar([
        'REQ',
        'sub$i',
        {
          'kinds': [1],
          'limit': 1
        }
      ]);
      expect(await cliente.siguiente(), ['EOSE', 'sub$i']);
    }
    cliente.enviar([
      'REQ',
      'una-mas',
      {
        'kinds': [1]
      }
    ]);
    expect((await cliente.siguiente())[0], 'CLOSED');
    cliente.enviar([
      'REQ',
      'sub0',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    expect(await cliente.siguiente(), ['EOSE', 'sub0']);

    // Usuario normal sigue publicando.
    final normal = Event.create(claves, kind: 1, content: 'hola');
    cliente.enviar(['EVENT', normal.toJson()]);
    final ok = await cliente.siguiente();
    // Primero llega el EVENT difundido a sub0 o el OK, según orden.
    final mensajes = [ok, await cliente.siguiente()];
    expect(
        mensajes.any((m) => m[0] == 'OK' && m[1] == normal.id && m[2] == true),
        isTrue);

    await ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('cubeta de tokens: ráfaga, corte y recarga', () {
    var ahora = 1000000;
    final cubeta = TokenBucket(nowMs: () => ahora);
    for (var i = 0; i < messageBurst; i++) {
      expect(cubeta.allow(), isTrue, reason: 'ráfaga $i');
    }
    expect(cubeta.allow(), isFalse);
    // 1 s después recargó messagesPerSecond tokens, ni uno más.
    ahora += 1000;
    for (var i = 0; i < messagesPerSecond; i++) {
      expect(cubeta.allow(), isTrue, reason: 'recarga $i');
    }
    expect(cubeta.allow(), isFalse);
    // Esperar mucho no acumula más que la ráfaga.
    ahora += 3600000;
    for (var i = 0; i < messageBurst; i++) {
      expect(cubeta.allow(), isTrue);
    }
    expect(cubeta.allow(), isFalse);
  });

  test('aviso rate-limited: máximo uno por segundo', () {
    var ahora = 1000000;
    final aviso = LimitedNotice(nowMs: () => ahora);
    expect(aviso.shouldWarn(), isTrue);
    // Inundar no genera más avisos dentro del mismo segundo.
    for (var i = 0; i < 10000; i++) {
      expect(aviso.shouldWarn(), isFalse);
    }
    ahora += rateLimitNoticeEveryMs - 1;
    expect(aviso.shouldWarn(), isFalse);
    ahora += 1;
    expect(aviso.shouldWarn(), isTrue);
    expect(aviso.shouldWarn(), isFalse);
  });

  test('inundación por WS: rate-limited y otra conexión sana', () async {
    final dir = await Directory.systemTemp.createTemp('relay_rate');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    final claves = NostrKeys.generate();
    final ev = Event.create(claves, kind: 1, content: 'inundación');

    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final abusivo = ClienteWs(ws);
    const total = messageBurst + 40;
    for (var i = 0; i < total; i++) {
      abusivo.enviar(['EVENT', ev.toJson()]);
    }
    var ok = 0, rateLimited = 0;
    // Leer hasta 2 s de silencio: los rechazados ya no reciben
    // un NOTICE cada uno (tope 1 aviso/s), así que no llegan
    // `total` respuestas.
    try {
      while (true) {
        final m = await abusivo.siguiente().timeout(const Duration(seconds: 2));
        if (m[0] == 'OK') ok++;
        if (m[0] == 'NOTICE' && '${m[1]}'.startsWith('rate-limited')) {
          rateLimited++;
        }
      }
    } on TimeoutException {
      // Silencio: el relay dejó de responder a la inundación.
    }
    // Solo la ráfaga (+ recarga durante el drenaje) se procesa;
    // el resto se rechaza sin verificar firma y casi sin avisar:
    // 1 aviso/s, no uno por rechazo.
    expect(ok, lessThan(total));
    expect(rateLimited, inInclusiveRange(1, 3));
    expect(ok + rateLimited, lessThan(total));

    // Otra conexión no comparte cubeta: publica normal.
    final ws2 = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final normal = ClienteWs(ws2);
    final ev2 = Event.create(claves, kind: 1, content: 'normal');
    normal.enviar(['EVENT', ev2.toJson()]);
    final r = await normal.siguiente();
    expect(r[0], 'OK');
    expect(r[2], isTrue);

    await ws.close();
    await ws2.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('RPC NIP-86: cuerpo gigante 413 sin auth, chico sigue 401', () async {
    final dir = await Directory.systemTemp.createTemp('relay_rpc_tope');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    final http = HttpClient();
    Future<int> postRpc(List<int> cuerpo) async {
      final req =
          await http.postUrl(Uri.parse('http://127.0.0.1:${relay.port}/'));
      req.headers.contentType = ContentType('application', 'nostr+json+rpc');
      req.add(cuerpo);
      final resp = await req.close();
      await resp.drain<void>();
      return resp.statusCode;
    }

    // Sin tope, esto se acumulaba entero en memoria y daba 401
    // recién al final (32 MiB -> +499 MB de RSS, banco/limites.py).
    expect(await postRpc(List.filled(maxMessage + 1, 0x78)), 413);
    // Un pedido de tamaño normal llega a la autenticación: 401.
    expect(await postRpc('{"method":"supportedmethods","params":[]}'.codeUnits),
        401);
    http.close(force: true);
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('handshake WS no negocia permessage-deflate', () async {
    final dir = await Directory.systemTemp.createTemp('relay_deflate');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    // Handshake crudo ofreciendo la extensión: dart:io la acepta
    // por defecto y no acota lo descomprimido, así que 65 KB en
    // el cable inflaban 64 MB antes del tope maxMessage
    // (banco/deflate.py). Sin negociar, el frame comprimido no
    // tiene cómo entrar y un cliente normal sigue andando.
    final socket = await Socket.connect('127.0.0.1', relay.port);
    socket.write('GET / HTTP/1.1\r\nHost: 127.0.0.1:${relay.port}\r\n'
        'Upgrade: websocket\r\nConnection: Upgrade\r\n'
        'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
        'Sec-WebSocket-Version: 13\r\n'
        'Sec-WebSocket-Extensions: permessage-deflate; '
        'client_max_window_bits\r\n\r\n');
    var respuesta = '';
    await for (final datos in socket.timeout(const Duration(seconds: 10))) {
      respuesta += String.fromCharCodes(datos);
      if (respuesta.contains('\r\n\r\n')) break;
    }
    expect(respuesta, contains('101'));
    expect(respuesta.toLowerCase(), isNot(contains('permessage-deflate')));
    socket.destroy();
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    await ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('tope de conexiones por IP: 429 y se libera al cerrar', () async {
    final dir = await Directory.systemTemp.createTemp('relay_conexiones');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // Topes chicos para no abrir 100 conexiones en el test.
    final relay = RelayNostr(almacen, connectionsPerIpCap: 3);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final abiertas = [
      for (var i = 0; i < 3; i++) await WebSocket.connect(url),
    ];
    // La cuarta de la misma IP no pasa el upgrade (sin tope se
    // multiplicaban rate limit y suscripciones por conexión:
    // 250 aceptadas de una IP, banco/limites.py).
    await expectLater(WebSocket.connect(url), throwsA(anything));
    // Cerrar una libera el lugar para otra.
    await abiertas.first.close();
    WebSocket? nueva;
    for (var i = 0; i < 50 && nueva == null; i++) {
      try {
        nueva = await WebSocket.connect(url);
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    expect(nueva, isNotNull);
    await nueva!.close();
    for (final ws in abiertas.skip(1)) {
      await ws.close();
    }
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('conexión muda sin pong se corta y libera el cupo', () async {
    final dir = await Directory.systemTemp.createTemp('relay_ping');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // Ping corto y un solo cupo por IP: si el mudo no se corta,
    // nadie más entra. Sin ping, el mudo retenía cupo y
    // suscripciones para siempre (banco/limites.py).
    final relay = RelayNostr(almacen,
        connectionsPerIpCap: 1,
        pingInterval: const Duration(milliseconds: 100));
    await relay.listen(port: 0);
    // Handshake crudo: después no lee ni responde pong, como un
    // cliente que desapareció sin mandar FIN.
    final socket = await Socket.connect('127.0.0.1', relay.port);
    socket.write('GET / HTTP/1.1\r\nHost: 127.0.0.1:${relay.port}\r\n'
        'Upgrade: websocket\r\nConnection: Upgrade\r\n'
        'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
        'Sec-WebSocket-Version: 13\r\n\r\n');
    final recibidos = <int>[];
    final cerrado = socket.listen(recibidos.addAll).asFuture<void>();
    // El relay manda ping (opcode 9) y al no haber pong cierra
    // (opcode 8 / EOF) en ~2 intervalos, no nunca.
    await cerrado.timeout(const Duration(seconds: 5));
    expect(recibidos.any((b) => b & 0x0F == 9), isTrue,
        reason: 'debió llegar un ping');
    // Cupo liberado: un cliente normal (responde pong solo)
    // entra y sigue vivo varios intervalos de ping.
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final cliente = ClienteWs(ws);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    cliente.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    final m = await cliente.siguiente();
    expect(m[0], 'EOSE');
    await ws.close();
    socket.destroy();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('consumidor lento: cola de salida llena lo corta y libera cupo',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_lento');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // Cola chica y 2 cupos por IP: lento + publicador llenan el
    // cupo; si el lento no se corta, nadie más entra. Sin tope de
    // cola, lo difundido se acumulaba en memoria del relay sin
    // techo (banco/bench_consumidor_lento.py: RSS +278 MB).
    final relay =
        RelayNostr(almacen, connectionsPerIpCap: 2, outputQueueCap: 512 * 1024);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final lento = await WebSocket.connect(url);
    var eoses = 0;
    final escucha = lento.listen((datos) {
      if ((datos as String).contains('"EOSE"')) eoses++;
    });
    for (var i = 0; i < 20; i++) {
      lento.add('["REQ","s$i",{"kinds":[20001]}]');
    }
    for (var i = 0; i < 100 && eoses < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(eoses, 20);
    escucha.pause(); // deja de leer: consumidor lento
    final publicador = ClienteWs(await WebSocket.connect(url));
    final claves = NostrKeys.generate();
    for (var i = 0; i < 5; i++) {
      final ev = Event.create(claves, kind: 20001, content: 'x' * 90000);
      publicador.enviar(['EVENT', ev.toJson()]);
      final ok = await publicador.siguiente();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue);
    }
    // El lento fue olvidado: entra un tercero y responde sano.
    WebSocket? nueva;
    for (var i = 0; i < 100 && nueva == null; i++) {
      try {
        nueva = await WebSocket.connect(url);
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    expect(nueva, isNotNull, reason: 'el cupo del lento debió liberarse');
    final honesto = ClienteWs(nueva!);
    honesto.enviar([
      'REQ',
      'h',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    expect((await honesto.siguiente())[0], 'EOSE');
    await escucha.cancel();
    await lento
        .close()
        .timeout(const Duration(seconds: 2), onTimeout: () => lento);
    await publicador.ws.close();
    await nueva.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('REQ grande de cliente que lee drena por tandas sin cortarse', () async {
    final dir = await Directory.systemTemp.createTemp('relay_req_grande');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // 60 eventos de 90 KB = 5,4 MB de respuesta, 10x el tope de
    // cola: encolarlo todo de una cortaría a un cliente honesto;
    // por tandas con drenaje llega completo con su EOSE.
    for (var i = 0; i < 60; i++) {
      almacen.save(Event(
        id: i.toRadixString(16).padLeft(64, '0'),
        pubkey: 'a' * 64,
        createdAt: 1700000000 + i,
        kind: 1,
        tags: const [],
        content: '$i' + 'x' * 90000,
        sig: 'b' * 128,
      ));
    }
    final relay = RelayNostr(almacen, outputQueueCap: 512 * 1024);
    await relay.listen(port: 0);
    final cliente =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    cliente.enviar([
      'REQ',
      'grande',
      {
        'kinds': [1],
        'limit': 60
      }
    ]);
    var eventos = 0;
    while (true) {
      final m = await cliente.siguiente();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      eventos++;
    }
    expect(eventos, 60);
    await cliente.ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('REQ en una consulta con cola recortada llega completo y en orden',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_req_recorte');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // 10 eventos de 90 KB con cola de 512 KiB: el peor caso
    // (limit x maxMessage = 1,25 MiB) entra en 4x la cola,
    // así que ids+bytes vienen en una sola consulta, pero
    // lo retenido se recorta a la cola (5 eventos) y la
    // cola restante se trae por tandas: el cliente que lee
    // recibe los 10 en orden, sin cortarse, y la reserva
    // se libera para el REQ siguiente en la misma conexión.
    for (var i = 0; i < 10; i++) {
      almacen.save(Event(
        id: i.toRadixString(16).padLeft(64, '0'),
        pubkey: 'a' * 64,
        createdAt: 1700000000 + i,
        kind: 1,
        tags: const [],
        content: '$i' + 'x' * 90000,
        sig: 'b' * 128,
      ));
    }
    final relay = RelayNostr(almacen, outputQueueCap: 512 * 1024);
    await relay.listen(port: 0);
    final cliente =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    for (var vuelta = 0; vuelta < 2; vuelta++) {
      cliente.enviar([
        'REQ',
        'recorte$vuelta',
        {
          'kinds': [1],
          'limit': 10
        }
      ]);
      final ids = <String>[];
      while (true) {
        final m = await cliente.siguiente();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT');
        ids.add((m[2] as Map)['id'] as String);
      }
      expect(ids,
          [for (var i = 9; i >= 0; i--) i.toRadixString(16).padLeft(64, '0')]);
    }
    await cliente.ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('registros negentropy acota con limite (tope+1)', () async {
    final dir = await Directory.systemTemp.createTemp('relay_limites_neg');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    for (var i = 0; i < 10; i++) {
      almacen.save(Event(
        id: i.toRadixString(16).padLeft(64, '0'),
        pubkey: 'a' * 64,
        createdAt: 1700000000 + i,
        kind: 1,
        tags: const [],
        content: 'evento $i',
        sig: 'b' * 128,
      ));
    }
    final filtro = Filter({
      'kinds': [1]
    });
    // Con limite 4 vienen 4 (el handler pide tope+1 y rechaza si
    // sobra la fila extra, sin cargar el set entero).
    expect(almacen.records(filtro, limit: 4).length, 4);
    expect(almacen.records(filtro, limit: 11).length, 10);
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('slowloris HTTP se corta por idle y el WS vivo no se toca', () async {
    final dir = await Directory.systemTemp.createTemp('relay_slowloris');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // Idle corto: la conexión a medio abrir cae en 1-2 ticks
    // (con el defecto de dart:io vivía hasta 240 s y no contaba
    // para el tope de conexiones, que es solo WS;
    // banco/bench_slowloris_http.py).
    final relay =
        RelayNostr(almacen, idleHttp: const Duration(milliseconds: 200));
    await relay.listen(port: 0);
    // WS honesto abierto antes: el idle HTTP no debe cortarlo
    // (socket detached tras el upgrade; su vida es el ping).
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final cliente = ClienteWs(ws);
    final socket = await Socket.connect('127.0.0.1', relay.port);
    socket.write('GET / HTTP/1.1\r\nHost: x\r\n'); // sin CRLF final
    await socket.listen((_) {}).asFuture<void>().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('el slowloris no se cortó'));
    // Varios ticks de idle después, el WS sigue atendiendo.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    cliente.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    final m = await cliente.siguiente();
    expect(m[0], 'EOSE');
    await ws.close();
    socket.destroy();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('rate limit HTTP por IP: 429 al pasar la ráfaga, WS no se toca',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_http_rate');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    // Ráfaga chica y recarga lenta: el test no espera tiempo real.
    final relay = RelayNostr(almacen, httpBurst: 3, httpPerSecond: 1);
    await relay.listen(port: 0);
    final http = HttpClient();
    Future<int> getInfo() async {
      final req =
          await http.getUrl(Uri.parse('http://127.0.0.1:${relay.port}/'));
      final resp = await req.close();
      await resp.drain<void>();
      return resp.statusCode;
    }

    // La ráfaga entra (info NIP-11), lo que sobra es 429: sin
    // tope, inundar GET competía por el hilo principal
    // (banco/bench_nip11_http.py).
    expect(
        [await getInfo(), await getInfo(), await getInfo()], everyElement(200));
    expect(await getInfo(), 429);
    expect(await getInfo(), 429);
    http.close(force: true);
    // El upgrade WS no consume la cubeta HTTP: con la cubeta
    // vacía igual conecta y atiende (reconectar en ráfaga es
    // legítimo; su tope es el de conexiones por IP).
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final cliente = ClienteWs(ws);
    cliente.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');
    await ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('rechazos sin eco gigante: id/subId/tipo/clave acotados', () async {
    final dir = await Directory.systemTemp.createTemp('relay_eco');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final cliente = ClienteWs(ws);
    final grande = 'x' * 100000;

    // Cada rechazo devolvía ~100 KB en eco (banco/bench_eco.py);
    // ahora ningún elemento de la respuesta pasa maxEchoControl y
    // el id/subId en eco queda en maxEchoId.
    Future<List<dynamic>> rechazo(List<dynamic> mensaje) async {
      cliente.enviar(mensaje);
      final r = await cliente.siguiente();
      for (final e in r) {
        if (e is String) expect(e.length, lessThanOrEqualTo(maxEchoControl));
      }
      return r;
    }

    expect((await rechazo([grande]))[0], 'NOTICE');
    final rReq = await rechazo([
      'REQ',
      grande,
      {
        'kinds': [1]
      }
    ]);
    expect(rReq[0], 'CLOSED');
    expect((rReq[1] as String).length, maxEchoId);
    final rCount = await rechazo([
      'COUNT',
      grande,
      {
        'kinds': [1]
      }
    ]);
    expect((rCount[1] as String).length, maxEchoId);
    final rNeg = await rechazo([
      'NEG-OPEN',
      grande,
      {
        'kinds': [1]
      },
      ''
    ]);
    expect(rNeg[0], 'NEG-ERR');
    expect((rNeg[1] as String).length, maxEchoId);
    expect(
        (await rechazo([
          'REQ',
          'ok',
          {
            '#$grande': ['a']
          }
        ]))[0],
        'CLOSED');
    final rEvento = await rechazo([
      'EVENT',
      {'id': grande}
    ]);
    expect(rEvento[0], 'OK');
    expect((rEvento[1] as String).length, maxEchoId);
    // Con forma de evento pero id gigante: el OK tampoco lo ecoa
    // entero (red de seguridad de Session.send).
    final rForma = await rechazo([
      'EVENT',
      {
        'id': grande,
        'pubkey': 'a' * 64,
        'created_at': 1,
        'kind': 1,
        'tags': [],
        'content': '',
        'sig': 'b' * 128,
      }
    ]);
    expect(rForma[0], 'OK');
    expect(rForma[2], isFalse);

    // El honesto sigue atendido tras los rechazos.
    cliente.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');
    await ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('created_at muy futuro se rechaza; adelanto chico y pasado entran',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_futuro');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final cliente = ClienteWs(ws);
    final claves = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Año 9999: OK falso y no se guarda (fijaría el feed y
    // envenenaría el reemplazable del autor).
    final futuro = Event.create(claves,
        kind: 1, content: 'spam futuro', createdAt: 253402300799);
    cliente.enviar(['EVENT', futuro.toJson()]);
    final rFuturo = await cliente.siguiente();
    expect(rFuturo[0], 'OK');
    expect(rFuturo[2], isFalse);
    expect(rFuturo[3], contains('futuro'));
    expect(almacen.totalCount, 0);

    // Reloj corrido unos minutos: dentro del adelanto, entra.
    final adelantado = Event.create(claves,
        kind: 1, content: 'reloj corrido', createdAt: ahora + 300);
    cliente.enviar(['EVENT', adelantado.toJson()]);
    expect((await cliente.siguiente())[2], isTrue);

    // Pasado sin tope inferior: historia vieja entra.
    final viejo = Event.create(claves,
        kind: 1, content: 'historia', createdAt: 1700000000);
    cliente.enviar(['EVENT', viejo.toJson()]);
    expect((await cliente.siguiente())[2], isTrue);
    expect(almacen.totalCount, 2);

    // NIP-11 declara el tope.
    final http = HttpClient();
    final req = await http.getUrl(Uri.parse('http://127.0.0.1:${relay.port}/'));
    final resp = await req.close();
    final info = await resp.transform(utf8.decoder).join();
    http.close();
    expect(
        info,
        contains('"created_at_upper_limit":'
            '$maxCreatedAtLeadSeconds'));

    await ws.close();
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });
}
