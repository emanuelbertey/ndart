/// NIP-03, parte relay: atestación OpenTimestamps kind
/// 1040. El evento sella otro: tag `e` con el id del
/// evento sellado (y relay hint ws(s) opcional), tag `k`
/// con su kind, y `content` con el archivo `.ots`
/// completo en base64. La spec exige (MUST) que la
/// prueba pruebe el id del tag `e` como digest y que el
/// `.ots` contenga al menos una atestación de Bitcoin;
/// una sola atestación y sin pendientes es SHOULD, así
/// que una prueba con pendientes además de la de Bitcoin
/// entra igual, pero una solo pendiente (promesa de
/// calendario, todavía sin bloque) no cumple el MUST y
/// se rechaza.
///
/// Acá se parsea el `.ots` de verdad (cabecera mágica de
/// 31 bytes, versión 1, hash sha256 igual al id sellado
/// y árbol de operaciones/atestaciones completo, sin
/// bytes sobrantes), no alcanza con que el base64
/// decodifique: un base64 cualquiera con un `e` no es
/// una atestación. Lo que el relay no hace es verificar
/// la atestación contra la cadena de Bitcoin (no tiene
/// nodo ni descarga nada): que el compromiso llegue a
/// la raíz Merkle del bloque declarado lo verifica el
/// cliente con su nodo, como en la spec. Tags
/// desconocidos pasan; se sirve por `#e`/`#k` como
/// cualquier evento.
///
/// NIP-03, relay side: OpenTimestamps attestation,
/// kind 1040. The event seals another one: an `e` tag
/// with the sealed event id (plus an optional ws(s)
/// relay hint), a `k` tag with its kind, and `content`
/// holding the whole `.ots` file in base64. The spec
/// requires (MUST) the proof to prove the `e` tag id
/// as its digest and the `.ots` to contain at least
/// one Bitcoin attestation; a single attestation with
/// no pending ones is only a SHOULD, so a proof with
/// pending attestations next to the Bitcoin one is
/// still accepted, but a pending-only proof (a
/// calendar promise, no block yet) does not meet the
/// MUST and is rejected.
///
/// The `.ots` is really parsed here (31-byte magic
/// header, version 1, sha256 hash equal to the sealed
/// id, and the full operation/attestation tree, with
/// no trailing bytes); base64 that merely decodes is
/// not enough: arbitrary base64 with an `e` tag is not
/// an attestation. What the relay does not do is check
/// the attestation against the Bitcoin chain (it has
/// no node and downloads nothing): whether the
/// commitment reaches the Merkle root of the declared
/// block is verified by the client with its own node,
/// as in the spec. Unknown tags pass through; the
/// event is served by `#e`/`#k` like any other.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'evento.dart';
import 'hex.dart';

String _invalido(String detalle) => 'invalid: $detalle (NIP-03)';

bool _esRelayHint(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Cabecera mágica del formato `.ots` (31 bytes).
const _magiaOts = [
  0x00, 0x4f, 0x70, 0x65, 0x6e, 0x54, 0x69, 0x6d, // \0OpenTim
  0x65, 0x73, 0x74, 0x61, 0x6d, 0x70, 0x73, 0x00, // estamps\0
  0x00, 0x50, 0x72, 0x6f, 0x6f, 0x66, 0x00, 0xbf, // \0Proof\0..
  0x89, 0xe2, 0xe8, 0x84, 0xe8, 0x92, 0x94,
];

/// Tag de atestación de bloque de Bitcoin (8 bytes).
const _tagBitcoin = [0x05, 0x88, 0x96, 0x0d, 0x73, 0xd7, 0x19, 0x01];

/// Operaciones del árbol sin operando (hashes, reverse,
/// hexlify) y con operando varbytes (append/prepend).
const _opsSinOperando = {0x02, 0x03, 0x08, 0x67, 0xf2, 0xf3};
const _opsConOperando = {0xf0, 0xf1};

/// Tope de nodos/profundidad del árbol: una prueba real
/// tiene decenas de operaciones; sin tope, un content de
/// 128 KiB de bytes 0xff/operaciones haría recursar el
/// parser sin límite en el hilo principal.
const _maxNodos = 10000;
const _maxProfundidad = 256;

/// Lector secuencial del `.ots`: cada lectura fuera de
/// rango o mal formada devuelve null y el validador
/// rechaza con el motivo del paso que falló.
class _Lector {
  _Lector(this.bytes);
  final Uint8List bytes;
  var pos = 0;
  var nodos = 0;
  var atestacionesBitcoin = 0;

  int? byte() => pos < bytes.length ? bytes[pos++] : null;

  /// Entero variable LEB128 (7 bits por byte, MSB de
  /// continuación), en su forma mínima: una codificación
  /// con bytes de más no es la que escribe un cliente
  /// OTS y se rechaza.
  int? varuint() {
    var valor = 0;
    var desplazamiento = 0;
    while (true) {
      final b = byte();
      if (b == null || desplazamiento > 56) return null;
      // Sin desbordar el int de 64 bits con un varuint
      // armado a mano (alturas/largos reales son chicos).
      if (desplazamiento == 56 && (b & 0x7f) > 1) return null;
      valor |= (b & 0x7f) << desplazamiento;
      desplazamiento += 7;
      if (b & 0x80 == 0) break;
    }
    // Forma mínima: el último grupo no puede ser cero si
    // hubo continuación (eso sería un byte de más).
    if (desplazamiento > 7 && valor >> (desplazamiento - 7) == 0) {
      return null;
    }
    return valor;
  }

  Uint8List? tomar(int n) {
    if (n < 0 || pos + n > bytes.length) return null;
    final parte = Uint8List.sublistView(bytes, pos, pos + n);
    pos += n;
    return parte;
  }

  /// varbytes: largo varuint + bytes.
  Uint8List? varbytes() {
    final largo = varuint();
    if (largo == null) return null;
    return tomar(largo);
  }

  bool _coincide(List<int> esperado) {
    final parte = tomar(esperado.length);
    if (parte == null) return false;
    for (var i = 0; i < esperado.length; i++) {
      if (parte[i] != esperado[i]) return false;
    }
    return true;
  }

  /// Atestación: ya se leyó el 0x00; sigue el tag de 8
  /// bytes y el payload varbytes. La de Bitcoin lleva la
  /// altura del bloque como varuint y nada más.
  bool atestacion() {
    final tag = tomar(8);
    if (tag == null) return false;
    final payload = varbytes();
    if (payload == null || payload.length > 8192) return false;
    var esBitcoin = true;
    for (var i = 0; i < 8; i++) {
      if (tag[i] != _tagBitcoin[i]) esBitcoin = false;
    }
    if (esBitcoin) {
      final lectorPayload = _Lector(payload);
      final altura = lectorPayload.varuint();
      if (altura == null ||
          altura == 0 ||
          lectorPayload.pos != payload.length) {
        return false;
      }
      atestacionesBitcoin++;
    }
    return true;
  }

  /// Un ítem del árbol: atestación (0x00) u operación
  /// seguida de su subárbol.
  bool item(int profundidad) {
    if (++nodos > _maxNodos || profundidad > _maxProfundidad) {
      return false;
    }
    final tag = byte();
    if (tag == null) return false;
    if (tag == 0x00) return atestacion();
    if (_opsConOperando.contains(tag)) {
      final operando = varbytes();
      if (operando == null || operando.isEmpty || operando.length > 4096) {
        return false;
      }
    } else if (!_opsSinOperando.contains(tag)) {
      return false;
    }
    return arbol(profundidad + 1);
  }

  /// Árbol de timestamp: ítems no finales marcados con
  /// 0xff y un ítem final sin marca.
  bool arbol(int profundidad) {
    while (pos < bytes.length && bytes[pos] == 0xff) {
      pos++;
      if (!item(profundidad)) return false;
    }
    return item(profundidad);
  }
}

/// Motivo si el `.ots` en base64 no es una prueba válida
/// para [idSellado]; null si lo es.
String? _motivoPruebaInvalida(String content, String idSellado) {
  if (content.isEmpty) {
    return _invalido('kind 1040 sin prueba .ots en content');
  }
  Uint8List bytes;
  try {
    bytes = base64Decode(content);
  } on FormatException {
    return _invalido('content no es base64 válido');
  }
  // Base64 canónico: sin blancos ni saltos y con el
  // padding justo, como lo escribe un cliente OTS; el
  // decodificador de Dart acepta variantes que acá no
  // deberían colarse como si fueran el archivo.
  if (base64Encode(bytes) != content) {
    return _invalido('content no es base64 canónico del .ots');
  }
  final lector = _Lector(bytes);
  if (!lector._coincide(_magiaOts)) {
    return _invalido('content no es un archivo .ots '
        '(cabecera mágica ausente)');
  }
  if (lector.varuint() != 1) {
    return _invalido('.ots de versión no soportada (solo 1)');
  }
  // El digest sellado es el id del evento: hash sha256
  // (0x08) de 32 bytes idénticos al tag e. Otro algoritmo
  // o otro digest prueba otra cosa, no este evento.
  if (lector.byte() != 0x08) {
    return _invalido('el digest del .ots no es sha256: no '
        'prueba el id del tag e');
  }
  final digest = lector.tomar(32);
  if (digest == null || bytesAHex(digest) != idSellado) {
    return _invalido('el digest del .ots no es el id del '
        'tag e');
  }
  if (!lector.arbol(0)) {
    return _invalido('árbol de la prueba .ots mal formado');
  }
  if (lector.pos != bytes.length) {
    return _invalido('bytes sobrantes al final del .ots');
  }
  if (lector.atestacionesBitcoin == 0) {
    return _invalido('la prueba .ots no contiene ninguna '
        'atestación de Bitcoin (solo pendientes no alcanza)');
  }
  return null;
}

/// null si no es kind 1040 o si está bien formado.
///
/// Returns the rejection reason when [evento] is a
/// malformed kind 1040 OpenTimestamps attestation, or
/// null when it is not kind 1040 or is well formed:
/// exactly one `e` tag with the sealed event id in
/// lowercase hex64 (and an optional ws(s) relay hint),
/// exactly one `k` tag with the sealed kind in plain
/// decimal, and `content` holding a canonical-base64
/// `.ots` proof (version 1) whose sha256 digest is the
/// sealed id and whose tree carries at least one
/// Bitcoin attestation. The reason is a ready-to-send
/// `invalid: ... (NIP-03)` string.
String? motivoSelloOtsInvalido(Evento evento) {
  if (evento.kind != 1040) return null;

  String? idSellado;
  var kinds = 0;
  for (final tag in evento.tags) {
    if (tag.isEmpty) continue;
    if (tag[0] == 'e') {
      if (idSellado != null) {
        return _invalido('kind 1040 sella un solo evento: '
            'tag e duplicado');
      }
      if (tag.length < 2 || tag.length > 3) {
        return _invalido('tag e debe ser ["e", <id>, '
            '<relay hint?>]');
      }
      if (!esHexMinuscula(tag[1], 64)) {
        return _invalido('id sellado en tag e debe ser '
            'hex64 en minúscula');
      }
      if (tag.length == 3 && !_esRelayHint(tag[2])) {
        return _invalido('relay hint de e no es una URL '
            'ws(s) válida');
      }
      idSellado = tag[1];
    } else if (tag[0] == 'k') {
      kinds++;
      if (kinds > 1) {
        return _invalido('tag k duplicado en kind 1040');
      }
      if (tag.length != 2) {
        return _invalido('tag k debe ser ["k", <kind>]');
      }
      final kind = int.tryParse(tag[1]);
      if (kind == null ||
          kind < 0 ||
          kind > 99999 ||
          kind.toString() != tag[1]) {
        return _invalido('tag k debe ser el kind del evento '
            'sellado, decimal sin ceros de más');
      }
    }
  }
  if (idSellado == null) {
    return _invalido('kind 1040 sin tag e del evento sellado');
  }
  if (kinds == 0) {
    return _invalido('kind 1040 sin tag k del kind sellado');
  }
  return _motivoPruebaInvalida(evento.content, idSellado);
}
