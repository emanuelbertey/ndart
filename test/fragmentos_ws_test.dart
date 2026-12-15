/// Transporte WS propio (lib/conexion_ws.dart): el tope de
/// mensaje se decide en la cabecera del frame, no tras
/// ensamblar sin límite como hacía dart:io (medido con
/// banco/bench_fragmentos_ws.py: 30 MiB fragmentados sin FIN
/// subían el RSS +40 MiB sin corte). Socket crudo: un cliente
/// WS normal no puede mandar estos frames.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ndart/claves.dart';
import 'package:ndart/config_relay.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

/// Frame cliente (enmascarado salvo que se pida lo contrario).
Uint8List frame(bool fin, int opcode, List<int> payload,
    {bool enmascarar = true, int? largoDeclarado}) {
  final mascara = [1, 2, 3, 4];
  final largo = largoDeclarado ?? payload.length;
  final salida = BytesBuilder()..addByte((fin ? 0x80 : 0) | opcode);
  final bitMascara = enmascarar ? 0x80 : 0;
  if (largo < 126) {
    salida.addByte(bitMascara | largo);
  } else if (largo <= 0xFFFF) {
    salida.add([bitMascara | 126, largo >> 8, largo & 0xFF]);
  } else {
    final datos = ByteData(8)..setUint64(0, largo);
    salida
      ..addByte(bitMascara | 127)
      ..add(datos.buffer.asUint8List());
  }
  if (enmascarar) {
    salida
      ..add(mascara)
      ..add([
        for (var i = 0; i < payload.length; i++) payload[i] ^ mascara[i & 3],
      ]);
  } else {
    salida.add(payload);
  }
  return salida.takeBytes();
}

/// Conexión cruda con handshake hecho y lectura de frames del
/// relay (sin máscara, como manda el servidor).
class Crudo {
  Crudo(this.socket, this._resto);
  final Socket socket;
  Uint8List _resto;
  final _esperas = <Completer<void>>[];

  static Future<Crudo> conectar(int puerto,
      {List<int> trasHandshake = const []}) async {
    final socket = await Socket.connect('127.0.0.1', puerto);
    final clave = base64Encode(List.generate(16, (i) => i));
    socket.write('GET / HTTP/1.1\r\nHost: 127.0.0.1:$puerto\r\n'
        'Upgrade: websocket\r\nConnection: Upgrade\r\n'
        'Sec-WebSocket-Key: $clave\r\nSec-WebSocket-Version: 13\r\n\r\n');
    if (trasHandshake.isNotEmpty) socket.add(trasHandshake);
    final crudo = Crudo(socket, Uint8List(0));
    socket.listen((datos) {
      crudo._resto = Uint8List.fromList([...crudo._resto, ...datos]);
      for (final espera in crudo._esperas) {
        if (!espera.isCompleted) espera.complete();
      }
      crudo._esperas.clear();
    }, onError: (_) {});
    // Esperar el 101 y descartar la cabecera HTTP.
    while (true) {
      final texto = latin1.decode(crudo._resto, allowInvalid: true);
      final fin = texto.indexOf('\r\n\r\n');
      if (fin >= 0) {
        expect(texto.substring(0, fin), contains('101'));
        crudo._resto = crudo._resto.sublist(fin + 4);
        return crudo;
      }
      await crudo._esperarDatos();
    }
  }

  Future<void> _esperarDatos() {
    final espera = Completer<void>();
    _esperas.add(espera);
    return espera.future.timeout(const Duration(seconds: 5));
  }

  /// Siguiente frame del relay: (opcode, payload).
  Future<(int, Uint8List)> siguienteFrame() async {
    while (true) {
      if (_resto.length >= 2) {
        final opcode = _resto[0] & 0x0F;
        var largo = _resto[1] & 0x7F;
        var cabecera = 2;
        if (largo == 126 && _resto.length >= 4) {
          largo = (_resto[2] << 8) | _resto[3];
          cabecera = 4;
        } else if (largo == 127 && _resto.length >= 10) {
          largo = ByteData.sublistView(_resto, 2, 10).getUint64(0);
          cabecera = 10;
        }
        if (largo < 126 || _resto.length >= cabecera) {
          if (_resto.length >= cabecera + largo) {
            final payload = _resto.sublist(cabecera, cabecera + largo);
            _resto = _resto.sublist(cabecera + largo);
            return (opcode, payload);
          }
        }
      }
      await _esperarDatos();
    }
  }

  Future<int> codigoCierre() async {
    final (opcode, payload) = await siguienteFrame();
    expect(opcode, 0x8, reason: 'se esperaba frame close');
    return (payload[0] << 8) | payload[1];
  }
}

void main() {
  // maxMensaje chico: el tope de bytes ensamblados es 3x.
  late RelayTest rt;
  setUp(() async =>
      rt = await levantar(config: const ConfigRelay(maxMensaje: 1024)));
  tearDown(() => rt.cerrar());

  test('mensaje fragmentado legítimo se ensambla y responde', () async {
    final crudo = await Crudo.conectar(rt.puerto);
    final req = utf8.encode('["REQ","s1",{"kinds":[1]}]');
    crudo.socket
      ..add(frame(false, 1, req.sublist(0, 10)))
      ..add(frame(false, 0, req.sublist(10, 20)))
      ..add(frame(true, 0, req.sublist(20)));
    final (opcode, payload) = await crudo.siguienteFrame();
    expect(opcode, 1);
    expect(jsonDecode(utf8.decode(payload))[0], 'EOSE');
    crudo.socket.destroy();
  });

  test('handshake y primer frame en el mismo envío no se pierden', () async {
    final req = utf8.encode('["REQ","s1",{"kinds":[1]}]');
    final crudo =
        await Crudo.conectar(rt.puerto, trasHandshake: frame(true, 1, req));
    final (opcode, payload) = await crudo.siguienteFrame();
    expect(opcode, 1);
    expect(jsonDecode(utf8.decode(payload))[0], 'EOSE');
    crudo.socket.destroy();
  });

  test('fragmentado que pasa el tope de bytes: cierre 1009', () async {
    final crudo = await Crudo.conectar(rt.puerto);
    // 2.000 + 2.000 bytes > 3 x 1.024: el segundo frame ya
    // sobra por su cabecera, sin esperar a que termine.
    crudo.socket
      ..add(frame(false, 1, List.filled(2000, 0x61)))
      ..add(frame(false, 0, List.filled(2000, 0x61)));
    expect(await crudo.codigoCierre(), 1009);
    crudo.socket.destroy();
  });

  test('flood de continuaciones vacías: cierre 1008', () async {
    // Regresión: el tope de bytes no frena continuaciones de
    // 0 bytes, que igual quedan como chunk en el ensamblador:
    // 10 millones subían el RSS +534 MiB sin corte
    // (banco/bench_fragmentos_vacios.py). Ahora el conteo de
    // fragmentos por mensaje tiene tope (limites.dart).
    final crudo = await Crudo.conectar(rt.puerto);
    final flood = BytesBuilder()..add(frame(false, 1, const []));
    for (var i = 0; i < 5000; i++) {
      flood.add(frame(false, 0, const []));
    }
    crudo.socket.add(flood.takeBytes());
    expect(await crudo.codigoCierre(), 1008);
    crudo.socket.destroy();
    // Y un mensaje fragmentado honesto sigue entrando.
    final cliente = await rt.conectar();
    cliente.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');
    await cliente.ws.close();
  });

  test('frame único con largo declarado gigante: 1009 sin payload', () async {
    final crudo = await Crudo.conectar(rt.puerto);
    crudo.socket.add(frame(true, 1, const [0x61], largoDeclarado: 1 << 30));
    expect(await crudo.codigoCierre(), 1009);
    crudo.socket.destroy();
  });

  test('frame sin máscara: cierre 1002', () async {
    final crudo = await Crudo.conectar(rt.puerto);
    crudo.socket.add(frame(true, 1, utf8.encode('[]'), enmascarar: false));
    expect(await crudo.codigoCierre(), 1002);
    crudo.socket.destroy();
  });

  test('ping se responde pong con el mismo payload', () async {
    final crudo = await Crudo.conectar(rt.puerto);
    crudo.socket.add(frame(true, 0x9, utf8.encode('hola')));
    final (opcode, payload) = await crudo.siguienteFrame();
    expect(opcode, 0xA);
    expect(utf8.decode(payload), 'hola');
    crudo.socket.destroy();
  });

  test('flood de ping: pongs acotados y cierre 1008', () async {
    // Regresión: el rate limit es por mensaje de texto, así
    // que 200.000 pings en pipeline recibían 200.000 pongs
    // (58.670/s, banco/bench_ping_ws.py) fuera de la cola de
    // salida acotada. Ahora la cubeta de control
    // (limites.dart) corta con 1008 al pasar la ráfaga.
    final crudo = await Crudo.conectar(rt.puerto);
    final flood = BytesBuilder();
    for (var i = 0; i < 200; i++) {
      flood.add(frame(true, 0x9, const []));
    }
    crudo.socket.add(flood.takeBytes());
    var pongs = 0;
    while (true) {
      final (opcode, payload) = await crudo.siguienteFrame();
      if (opcode == 0x8) {
        expect((payload[0] << 8) | payload[1], 1008);
        break;
      }
      expect(opcode, 0xA);
      pongs++;
    }
    expect(pongs, lessThanOrEqualTo(20));
    crudo.socket.destroy();
    // Y un cliente honesto sigue atendido tras el corte.
    final cliente = await rt.conectar();
    cliente.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');
    await cliente.ws.close();
  });

  test('goteo de a 1 byte: se ensambla sin frenar el relay', () async {
    // Regresión: consumir los chunks con removeAt(0) volvía
    // cuadrático el consumo (bench_goteo_ws.py: 96 KiB de a
    // 1 byte, 34,6 s de freno). Tope grande para que el frame
    // de 40.000 bytes entre y junte miles de chunks.
    final grande =
        await levantar(config: const ConfigRelay(maxMensaje: 131072));
    try {
      final crudo = await Crudo.conectar(grande.puerto);
      final datos = frame(true, 1, List.filled(40000, 0x61));
      for (var i = 0; i < datos.length; i++) {
        crudo.socket.add([datos[i]]);
        await crudo.socket.flush();
      }
      final reloj = Stopwatch()..start();
      final (opcode, payload) = await crudo.siguienteFrame();
      reloj.stop();
      expect(opcode, 1); // NOTICE por JSON inválido
      expect(jsonDecode(utf8.decode(payload))[0], 'NOTICE');
      expect(reloj.elapsed, lessThan(const Duration(seconds: 5)));
      crudo.socket.destroy();
    } finally {
      await grande.cerrar();
    }
  });

  test('desenmascarado exacto en largos borde de palabra', () async {
    // El desenmascarado va por palabras de 64 bits con cola byte
    // a byte (conexion_ws.dart): un patrón no repetitivo en el
    // tipo desconocido vuelve en el NOTICE y tiene que llegar
    // idéntico en cada largo, sobre todo cruzando múltiplos de
    // 4 y de 8.
    final crudo = await Crudo.conectar(rt.puerto);
    for (final largo in [...List.generate(21, (i) => i), 60, 61]) {
      final tipo =
          List.generate(largo, (i) => String.fromCharCode(97 + i % 26)).join();
      crudo.socket.add(frame(true, 1, utf8.encode('["$tipo"]')));
      final (opcode, payload) = await crudo.siguienteFrame();
      expect(opcode, 1, reason: 'largo $largo');
      final mensaje = jsonDecode(utf8.decode(payload)) as List;
      expect(mensaje[0], 'NOTICE', reason: 'largo $largo');
      expect(mensaje[1], contains(tipo), reason: 'largo $largo');
    }
    crudo.socket.destroy();
    // Largo grande: un EVENT firmado con contenido patrón de
    // 5.001 caracteres solo da OK si cada byte desenmascarado
    // es exacto (el hash cubre todo el contenido).
    final grande =
        await levantar(config: const ConfigRelay(maxMensaje: 131072));
    try {
      final crudoGrande = await Crudo.conectar(grande.puerto);
      final contenido =
          List.generate(5001, (i) => String.fromCharCode(97 + i % 26)).join();
      final evento =
          Evento.crear(ClavesNostr.generar(), kind: 1, content: contenido);
      crudoGrande.socket.add(
          frame(true, 1, utf8.encode(jsonEncode(['EVENT', evento.aJson()]))));
      final (opcode, payload) = await crudoGrande.siguienteFrame();
      expect(opcode, 1);
      final ok = jsonDecode(utf8.decode(payload)) as List;
      expect(ok[0], 'OK');
      expect(ok[1], evento.id);
      expect(ok[2], isTrue);
      crudoGrande.socket.destroy();
    } finally {
      await grande.cerrar();
    }
  });

  test('tras el abuso, un cliente honesto sigue atendido', () async {
    final crudo = await Crudo.conectar(rt.puerto);
    crudo.socket.add(frame(false, 1, List.filled(4000, 0x61)));
    expect(await crudo.codigoCierre(), 1009);
    crudo.socket.destroy();
    final cliente = await rt.conectar();
    cliente.enviar([
      'REQ',
      's1',
      {
        'kinds': [1]
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');
    await cliente.ws.close();
  });
}
