/// Transporte WebSocket propio (RFC 6455, solo servidor): el
/// framing lo hace el relay y no dart:io, porque dart:io
/// ensambla el mensaje entero sin tope y recién lo entrega
/// completo — el maxMessage de limites.dart se chequeaba
/// sobre el string ya inflado, así que un cliente crudo
/// mandando frames de continuación sin FIN (o un frame con
/// largo declarado gigante) acumulaba sin límite en memoria
/// antes de cualquier rechazo, y el rate limit no aplica
/// porque nunca llega un mensaje completo. Medido con
/// banco/bench_fragmentos_ws.py: 30 MiB fragmentados sin FIN
/// subieron el RSS de 291 a 331 MiB sin corte, y un frame
/// declarado de 1 GiB quedó abierto goteando. Es la misma
/// clase de hueco que permessage-deflate (ver limites.dart),
/// por la vía del ensamblado.
///
/// Acá el largo declarado se mira en la cabecera del frame:
/// si el mensaje ensamblado pasaría [ConexionWs.maxBytesMensaje]
/// se cierra con 1009 sin leer el payload. El tope es en
/// bytes y vale 3x maxMessage: un mensaje que pasa el tope
/// de caracteres de relay.dart ocupa como mucho 3 bytes
/// UTF-8 por code unit UTF-16, así que ningún mensaje
/// honesto se corta antes que antes y la memoria por
/// conexión queda acotada a ese tope más un chunk del
/// socket (mismo banco tras el cambio: cierre 1009 en
/// ambos vectores y RSS plano, 283 -> 283 MiB). Sin
/// extensiones negociadas (nada de
/// permessage-deflate): un frame con RSV puesto es error de
/// protocolo 1002, igual que sin máscara, control
/// fragmentado, continuación sin mensaje abierto o texto
/// que no es UTF-8 válido (1007).
///
/// Own WebSocket transport (RFC 6455, server only): the relay
/// does the framing itself instead of dart:io, because dart:io
/// assembles the whole message with no cap and only delivers it
/// complete — the maxMessage cap in limites.dart was checked on
/// the already inflated string, so a raw client sending
/// continuation frames without FIN (or a frame with a huge
/// declared length) piled up without limit in memory before any
/// rejection, and the rate limit never applies because no
/// complete message ever arrives. Here the declared length is
/// read in the frame header: if the assembled message would
/// pass [ConexionWs.maxBytesMensaje] the connection closes with
/// 1009 without reading the payload. The cap is in bytes and is
/// 3x maxMessage: a message passing the character cap in
/// relay.dart takes at most 3 UTF-8 bytes per UTF-16 code unit,
/// so no honest message is cut earlier than before and memory
/// per connection stays bounded by that cap plus one socket
/// chunk. No extensions are negotiated (no
/// permessage-deflate): a frame with RSV set is protocol error
/// 1002, as are an unmasked frame, a fragmented control frame,
/// a continuation with no open message, or text that is not
/// valid UTF-8 (1007).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'limites.dart'
    show
        CubetaTokens,
        controlWsPorSegundo,
        maxFragmentosMensaje,
        rafagaControlWs;

/// GUID fijo del handshake RFC 6455 para el accept.
///
/// Fixed RFC 6455 handshake GUID for the accept value.
const _guid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

/// Bytes escritos sin flush antes de esperar drenaje en
/// [ConexionWs.agregarFlujo]: acota lo que el buffer del
/// socket puede acumular por encima de la cola de salida
/// (cola_salida.dart) sin pagar un flush por mensaje.
///
/// Bytes written without flushing before waiting for drain in
/// [ConexionWs.agregarFlujo]: bounds what the socket buffer can
/// pile up above the output queue (cola_salida.dart) without
/// paying a flush per message.
const _topeSinFlush = 256 * 1024;

/// Chunks de entrada vivos antes de fusionarlos en uno solo
/// (ver el comentario de `_trozos` en [ConexionWs]).
///
/// Live input chunks before merging them into one (see the
/// `_trozos` comment in [ConexionWs]).
const _topeTrozos = 8192;

/// Una conexión WebSocket aceptada, con tope de mensaje
/// ensamblado y ping periódico. Los mensajes de texto llegan
/// como [String] por [mensajes]; los binarios como
/// [Uint8List] (relay.dart los rechaza: Nostr es texto).
///
/// One accepted WebSocket connection, with a cap on the
/// assembled message and a periodic ping. Text messages arrive
/// as [String] on [mensajes]; binary ones as [Uint8List]
/// (relay.dart rejects those: Nostr is text).
class ConexionWs {
  ConexionWs._(this._socket,
      {required this.maxBytesMensaje, required Duration intervaloPing}) {
    _socket.setOption(SocketOption.tcpNoDelay, true);
    _suscripcion = _socket.listen(_alDatos,
        onDone: _alFin, onError: (Object _) => _alFin());
    // Ping periódico: sin pong en el intervalo se destruye
    // el socket y el cupo se libera (ver limites.dart,
    // intervaloPingWs). Un cliente vivo responde pong a
    // nivel protocolo aunque la app esté ociosa.
    _ping = Timer.periodic(intervaloPing, (_) {
      if (_cerrada) return;
      if (_pongPendiente) {
        destruir();
        return;
      }
      _pongPendiente = true;
      _escribirFrame(0x9, const []);
    });
  }

  /// Tope de bytes del mensaje ensamblado (ver arriba).
  ///
  /// Byte cap on the assembled message (see above).
  final int maxBytesMensaje;

  final Socket _socket;
  final _mensajes = StreamController<dynamic>();
  late final StreamSubscription<Uint8List> _suscripcion;
  late final Timer _ping;
  var _pongPendiente = false;

  /// Cubeta de frames de control entrantes (ping/pong): sin
  /// ella un ping en pipeline forzaba un pong por frame sin
  /// techo ni cola acotada (ver limites.dart).
  ///
  /// Token bucket for incoming control frames (ping/pong):
  /// without it a pipelined ping forced one pong per frame with
  /// no ceiling and no bounded queue (see limites.dart).
  final _cubetaControl =
      CubetaTokens(rafaga: rafagaControlWs, porSegundo: controlWsPorSegundo);

  /// true desde que se inicia el cierre (propio, del cliente
  /// o por error de protocolo): no se entregan mensajes ni
  /// se escribe nada más que el frame close ya mandado.
  ///
  /// True once closing starts (ours, the client's, or a
  /// protocol error): no messages are delivered and nothing is
  /// written beyond the close frame already sent.
  var _cerrada = false;
  var _finAvisado = false;
  Timer? _destruccion;

  // Entrada: chunks del socket sin consumir, con índice del
  // primero vivo y offset dentro de él. No se copia el
  // buffer por chunk: un goteo de a 1 byte contra un mensaje
  // de 384 KiB copiaría el acumulado en cada byte
  // (cuadrático en el hilo principal). Tampoco se consume
  // con removeAt(0): desplaza la lista entera por chunk y el
  // mismo goteo volvía cuadrático el consumo al completar el
  // frame (medido con banco/bench_goteo_ws.py: frame de
  // 96 KiB de a 1 byte, 34,6 s de freno tras el último byte
  // y un GET honesto en paralelo muerto por timeout). Se
  // avanza el índice y la lista se compacta de vez en
  // cuando; si los chunks vivos pasan [_topeTrozos] se
  // fusionan en uno, para acotar también la memoria de
  // objetos chunk (uno por byte goteado).
  final _trozos = <Uint8List>[];
  var _primerTrozo = 0;
  var _desplazamiento = 0;
  var _enTrozos = 0;

  // Mensaje fragmentado en curso: opcode inicial (1 texto,
  // 2 binario), partes, bytes y fragmentos acumulados. El
  // conteo de fragmentos también tiene tope
  // (maxFragmentosMensaje): el de bytes no frena las
  // continuaciones vacías, que igual quedan guardadas como
  // chunk en _partes.
  int? _opcodeFragmentado;
  final _partes = BytesBuilder(copy: false);
  var _bytesFragmentado = 0;
  var _fragmentosMensaje = 0;

  /// Mensajes completos del cliente; se cierra cuando la
  /// conexión termina por cualquier vía.
  ///
  /// Complete messages from the client; closes when the
  /// connection ends by any path.
  Stream<dynamic> get mensajes => _mensajes.stream;

  /// Acepta el upgrade de [solicitud] (ya validado como
  /// pedido de upgrade por relay.dart) y devuelve la
  /// conexión, o null si falta la clave del handshake
  /// (responde 400). No se negocia ninguna extensión ni
  /// subprotocolo, como antes con dart:io.
  ///
  /// Accepts the upgrade in [solicitud] (already validated as
  /// an upgrade request by relay.dart) and returns the
  /// connection, or null if the handshake key is missing
  /// (answers 400; a wrong version answers 426). No extension
  /// or subprotocol is negotiated, as before with dart:io.
  static Future<ConexionWs?> aceptar(HttpRequest solicitud,
      {required int maxBytesMensaje, required Duration intervaloPing}) async {
    final clave = solicitud.headers.value('sec-websocket-key');
    if (clave == null || clave.isEmpty) {
      solicitud.response.statusCode = 400;
      await solicitud.response.close();
      return null;
    }
    if (solicitud.headers.value('sec-websocket-version') != '13') {
      solicitud.response
        ..statusCode = 426
        ..headers.set('sec-websocket-version', '13');
      await solicitud.response.close();
      return null;
    }
    final acepta =
        base64Encode(sha1.convert(utf8.encode('$clave$_guid')).bytes);
    final socket = await solicitud.response.detachSocket(writeHeaders: false);
    socket.write('HTTP/1.1 101 Switching Protocols\r\n'
        'Upgrade: websocket\r\n'
        'Connection: Upgrade\r\n'
        'Sec-WebSocket-Accept: $acepta\r\n'
        '\r\n');
    return ConexionWs._(socket,
        maxBytesMensaje: maxBytesMensaje, intervaloPing: intervaloPing);
  }

  // --- Salida -------------------------------------------------

  void _escribirFrame(int opcode, List<int> payload) {
    if (_cerrada && opcode != 0x8) return;
    final n = payload.length;
    final cabecera = BytesBuilder(copy: false)..addByte(0x80 | opcode);
    if (n < 126) {
      cabecera.addByte(n);
    } else if (n <= 0xFFFF) {
      cabecera.add([126, n >> 8, n & 0xFF]);
    } else {
      final largo = ByteData(8)..setUint64(0, n);
      cabecera
        ..addByte(127)
        ..add(largo.buffer.asUint8List());
    }
    // Cabecera y payload en un solo buffer: dos `add` serían
    // dos segmentos por mensaje (tcpNoDelay está puesto).
    final frame = BytesBuilder(copy: false)
      ..add(cabecera.takeBytes())
      ..add(payload);
    try {
      _socket.add(frame.takeBytes());
    } catch (_) {
      // Socket ya destruido: el fin llega por onDone/onError.
    }
  }

  /// Bomba de la cola de salida: escribe cada payload (ya en
  /// bytes UTF-8, cola_salida.dart) como un frame y espera
  /// drenaje cada [_topeSinFlush] bytes, así el buffer del
  /// socket no acumula por encima de la cola acotada (con
  /// `add` sin flush dart:io acumula sin límite; ver
  /// cola_salida.dart). Termina cuando el flujo termina o la
  /// conexión se cierra.
  ///
  /// Output-queue pump: writes each payload (already UTF-8
  /// bytes, cola_salida.dart) as one frame and waits for drain
  /// every [_topeSinFlush] bytes, so the socket buffer does
  /// not pile up above the bounded queue (with `add` and no
  /// flush, dart:io accumulates without limit; see
  /// cola_salida.dart). Ends when the stream ends or the
  /// connection closes.
  Future<void> agregarFlujo(Stream<Uint8List> flujo) async {
    var sinFlush = 0;
    try {
      await for (final bytes in flujo) {
        if (_cerrada) break;
        _escribirFrame(0x1, bytes);
        sinFlush += bytes.length;
        if (sinFlush >= _topeSinFlush) {
          sinFlush = 0;
          await _socket.flush();
        }
      }
      if (!_cerrada) await _socket.flush();
    } catch (_) {
      // Socket cortado en plena bomba: el fin se avisa por
      // mensajes y la cola ya se descartó al olvidar.
    }
  }

  /// Cierre ordenado: manda el frame close, espera que salga
  /// (con tope, un consumidor lento no lo frena) y destruye
  /// el socket si el cliente no cierra el suyo. Idempotente.
  ///
  /// Orderly close: sends the close frame with [codigo] and
  /// [razon], waits for it to go out (capped, so a slow
  /// consumer cannot stall it), and destroys the socket if the
  /// client does not close its side. Idempotent.
  Future<void> cerrar([int codigo = 1000, String razon = '']) async {
    if (_cerrada) return;
    _cerrada = true;
    _ping.cancel();
    // Dejar de leer: si el cliente sigue inundando tras el
    // cierre, descartar chunk a chunk le hace churn al heap
    // (RSS +10 MiB medidos en el banco); pausado, la ventana
    // TCP se cierra y se frena solo hasta la destrucción.
    _suscripcion.pause();
    final razonBytes = utf8.encode(razon);
    final largoRazon = razonBytes.length > 123 ? 123 : razonBytes.length;
    final payload = Uint8List(2 + largoRazon)
      ..[0] = codigo >> 8
      ..[1] = codigo & 0xFF
      ..setRange(2, 2 + largoRazon, razonBytes);
    _escribirFrame(0x8, payload);
    _avisarFin();
    try {
      await _socket.flush().timeout(const Duration(seconds: 1));
      // FIN tras el close: el cliente puede leer el código
      // aunque siga mandando; lo que llegue se descarta y a
      // los 2 s se destruye igual.
      await _socket.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
    _programarDestruccion();
  }

  /// Corte inmediato sin handshake de cierre (ping sin pong).
  ///
  /// Immediate cut with no closing handshake (ping without
  /// pong).
  void destruir() {
    if (_cerrada) {
      _socket.destroy();
      return;
    }
    _cerrada = true;
    _ping.cancel();
    _avisarFin();
    _socket.destroy();
  }

  void _programarDestruccion() {
    _destruccion ??= Timer(const Duration(seconds: 2), _socket.destroy);
  }

  void _avisarFin() {
    if (_finAvisado) return;
    _finAvisado = true;
    _mensajes.close();
  }

  void _alFin() {
    _ping.cancel();
    _destruccion?.cancel();
    _cerrada = true;
    _avisarFin();
    _socket.destroy();
  }

  // --- Entrada ------------------------------------------------

  void _alDatos(Uint8List datos) {
    if (_cerrada) return; // drenaje tras close: se descarta
    _trozos.add(datos);
    _enTrozos += datos.length;
    if (_trozos.length - _primerTrozo > _topeTrozos) _fusionarTrozos();
    _procesar();
  }

  /// Deja todo lo sin consumir en un solo chunk. Cuesta copiar
  /// [_enTrozos] bytes, pero solo pasa cada [_topeTrozos]
  /// chunks nuevos: con goteo de a 1 byte el copiado total de
  /// un mensaje de 384 KiB queda en ~9 MiB.
  ///
  /// Leaves everything unconsumed in a single chunk. It costs
  /// copying [_enTrozos] bytes, but only happens every
  /// [_topeTrozos] new chunks, so a 1-byte drip stays cheap.
  void _fusionarTrozos() {
    final fusion = Uint8List(_enTrozos);
    var escritos = 0;
    for (var i = _primerTrozo; i < _trozos.length; i++) {
      final trozo = _trozos[i];
      final desde = i == _primerTrozo ? _desplazamiento : 0;
      fusion.setRange(escritos, escritos + trozo.length - desde, trozo, desde);
      escritos += trozo.length - desde;
    }
    _trozos
      ..clear()
      ..add(fusion);
    _primerTrozo = 0;
    _desplazamiento = 0;
  }

  /// Los primeros [n] bytes sin consumirlos (n chico: la
  /// cabecera de un frame).
  ///
  /// The first [n] bytes without consuming them (small n: a
  /// frame header).
  Uint8List _mirar(int n) {
    final salida = Uint8List(n);
    var escritos = 0;
    var indice = _primerTrozo;
    var desplazamiento = _desplazamiento;
    while (escritos < n) {
      final trozo = _trozos[indice];
      final tomar = trozo.length - desplazamiento < n - escritos
          ? trozo.length - desplazamiento
          : n - escritos;
      salida.setRange(escritos, escritos + tomar, trozo, desplazamiento);
      escritos += tomar;
      indice++;
      desplazamiento = 0;
    }
    return salida;
  }

  /// Consume y devuelve los primeros [n] bytes.
  ///
  /// Consumes and returns the first [n] bytes.
  Uint8List _consumir(int n) {
    final salida = _mirar(n);
    var quedan = n;
    while (quedan > 0) {
      final trozo = _trozos[_primerTrozo];
      final disponible = trozo.length - _desplazamiento;
      if (disponible <= quedan) {
        quedan -= disponible;
        _primerTrozo++;
        _desplazamiento = 0;
      } else {
        _desplazamiento += quedan;
        quedan = 0;
      }
    }
    _enTrozos -= n;
    if (_primerTrozo == _trozos.length) {
      _trozos.clear();
      _primerTrozo = 0;
    } else if (_primerTrozo > 1024 && _primerTrozo * 2 > _trozos.length) {
      _trozos.removeRange(0, _primerTrozo);
      _primerTrozo = 0;
    }
    return salida;
  }

  void _procesar() {
    while (!_cerrada) {
      if (_enTrozos < 2) return;
      final inicio = _mirar(2);
      final fin = inicio[0] & 0x80 != 0;
      final rsv = inicio[0] & 0x70;
      final opcode = inicio[0] & 0x0F;
      final enmascarado = inicio[1] & 0x80 != 0;
      final largo7 = inicio[1] & 0x7F;
      // Sin máscara, con RSV o con opcode reservado se corta
      // ya con 2 bytes: esperar la cabecera completa de un
      // frame sin máscara esperaría 4 bytes de máscara que
      // nunca vienen.
      if (!enmascarado ||
          rsv != 0 ||
          (opcode >= 0x3 && opcode <= 0x7) ||
          opcode >= 0xB) {
        cerrar(1002);
        return;
      }
      final largoCabecera = 2 +
          (largo7 == 126
              ? 2
              : largo7 == 127
                  ? 8
                  : 0) +
          4;
      if (_enTrozos < largoCabecera) return;
      final cabecera = _mirar(largoCabecera);
      var largo = largo7;
      var posMascara = 2;
      if (largo7 == 126) {
        largo = (cabecera[2] << 8) | cabecera[3];
        posMascara = 4;
      } else if (largo7 == 127) {
        // El bit alto del largo de 64 bits debe ser 0
        // (RFC 6455); un largo que no entra en el tope se
        // rechaza acá, sin leer el payload.
        if (cabecera[2] & 0x80 != 0) {
          cerrar(1002);
          return;
        }
        largo = ByteData.sublistView(cabecera, 2, 10).getUint64(0);
        posMascara = 10;
      }
      final esControl = opcode >= 0x8;
      if (esControl && (!fin || largo > 125)) {
        cerrar(1002);
        return;
      }
      if (!esControl) {
        if (opcode == 0x0 && _opcodeFragmentado == null) {
          cerrar(1002);
          return;
        }
        if (opcode != 0x0 && _opcodeFragmentado != null) {
          cerrar(1002);
          return;
        }
        // El tope se decide con el largo declarado: no se
        // espera ni se bufferea un payload que ya sobra.
        if (_bytesFragmentado + largo > maxBytesMensaje) {
          cerrar(1009);
          return;
        }
      }
      if (_enTrozos < largoCabecera + largo) return; // falta payload
      _consumir(largoCabecera);
      final payload = _consumir(largo);
      _desenmascarar(payload, cabecera, posMascara);
      _alFrame(fin, opcode, payload);
    }
  }

  /// Desenmascara [payload] con la máscara de 4 bytes que va en
  /// [cabecera] desde [posMascara], por palabras de 64 bits: el
  /// XOR byte a byte cobraba ~0,21 ms por frame de 100 KB en el
  /// hilo principal (decodificar el UTF-8 de ese frame cuesta
  /// ~0,01 ms), y el rate-limit recién se cobra tras decodificar,
  /// así que inundar con frames grandes lo pagaba entero aunque
  /// cada mensaje se rechazara — medido con
  /// banco/bench_mascara_ws.py: 30 conexiones x 150 frames de
  /// 100 KB tardaban 2,0-2,7 s en drenar y dejaban el REQ de
  /// un honesto en ~1,1-2,0 s de mediana; por palabras
  /// (~0,02 ms/100 KB) drenan en 1,0-1,4 s y el honesto baja
  /// a ~0,65-1,16 s (lo que queda es leer/copiar/decodificar
  /// 450 MB en el mismo hilo). La máscara se repite cada 4
  /// bytes, así que
  /// la palabra de 64 es el mismo patrón dos veces; el orden de
  /// bytes de la palabra sigue el del host y la cola (<8 bytes)
  /// va byte a byte. [payload] viene de [_consumir], lista
  /// nueva con offset 0; si no estuviera alineada se cae al
  /// byte a byte.
  ///
  /// Unmasks [payload] with the 4-byte mask in [cabecera] at
  /// [posMascara], 64 bits at a time: byte-by-byte XOR cost
  /// about 0.21 ms per 100 KB frame on the main thread (UTF-8
  /// decoding that frame costs about 0.01 ms), and the rate
  /// limit is only charged after decoding, so flooding with
  /// large frames paid it in full even though every message was
  /// rejected. The mask repeats every 4 bytes, so the 64-bit
  /// word is the same pattern twice; the word's byte order
  /// follows the host and the tail (under 8 bytes) goes byte by
  /// byte. [payload] comes from [_consumir], a fresh list at
  /// offset 0; if it were unaligned, this falls back to bytes.
  void _desenmascarar(Uint8List payload, Uint8List cabecera, int posMascara) {
    final m0 = cabecera[posMascara];
    final m1 = cabecera[posMascara + 1];
    final m2 = cabecera[posMascara + 2];
    final m3 = cabecera[posMascara + 3];
    var i = 0;
    if (payload.offsetInBytes % 8 == 0 && payload.length >= 8) {
      final m32 = Endian.host == Endian.little
          ? m0 | (m1 << 8) | (m2 << 16) | (m3 << 24)
          : (m0 << 24) | (m1 << 16) | (m2 << 8) | m3;
      final palabra = m32 | (m32 << 32);
      final palabras = Uint64List.view(
          payload.buffer, payload.offsetInBytes, payload.length ~/ 8);
      for (var j = 0; j < palabras.length; j++) {
        palabras[j] ^= palabra;
      }
      i = palabras.length * 8;
    }
    final mascara = [m0, m1, m2, m3];
    for (; i < payload.length; i++) {
      payload[i] ^= mascara[i & 3];
    }
  }

  void _alFrame(bool fin, int opcode, Uint8List payload) {
    switch (opcode) {
      case 0x8: // close
        if (payload.length == 1) {
          cerrar(1002);
          return;
        }
        var codigo = 1000;
        if (payload.length >= 2) {
          codigo = (payload[0] << 8) | payload[1];
          // Códigos que no se pueden mandar en un close.
          if (codigo < 1000 || codigo == 1005 || codigo == 1006) {
            codigo = 1000;
          }
        }
        cerrar(codigo);
      case 0x9: // ping: pong con el mismo payload
        if (!_cubetaControl.permitir()) {
          cerrar(1008, 'control rate-limit');
          return;
        }
        _escribirFrame(0xA, payload);
      case 0xA: // pong
        if (!_cubetaControl.permitir()) {
          cerrar(1008, 'control rate-limit');
          return;
        }
        _pongPendiente = false;
      default: // texto, binario o continuación
        if (++_fragmentosMensaje > maxFragmentosMensaje) {
          cerrar(1008, 'demasiados fragmentos');
          return;
        }
        if (opcode != 0x0) _opcodeFragmentado = opcode;
        _partes.add(payload);
        _bytesFragmentado += payload.length;
        if (!fin) return;
        final opcodeMensaje = _opcodeFragmentado!;
        final bytes = _partes.takeBytes();
        _opcodeFragmentado = null;
        _bytesFragmentado = 0;
        _fragmentosMensaje = 0;
        if (opcodeMensaje == 0x1) {
          final String texto;
          try {
            texto = utf8.decode(bytes);
          } on FormatException {
            cerrar(1007);
            return;
          }
          _mensajes.add(texto);
        } else {
          _mensajes.add(bytes);
        }
    }
  }
}
