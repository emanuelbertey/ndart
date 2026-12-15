/// Núcleo del protocolo binario Negentropy V1 (NIP-77), sin transporte.
///
/// Mensaje = byte de versión 0x61 + rangos adyacentes que cubren todo
/// el espacio; cada rango es [bound, modo, payload]:
/// - bound: varint de timestamp codificado (0 = infinito; si no,
///   1 + timestamp - timestamp del bound anterior) + varint con el
///   largo del prefijo de id + prefijo. Un registro (ts, id) es menor
///   que el bound si ts < bound.ts, o ts == bound.ts y el prefijo de
///   id de ese largo es lexicográficamente menor que el del bound.
/// - modo 0 Skip (sin payload), 1 Fingerprint (16 bytes),
///   2 IdList (varint cantidad + ids de 32 bytes).
/// Varint base128 MSB primero: bit alto en todos menos el último.
/// Fingerprint: suma mód 2^256 de los ids como enteros little-endian,
/// serializada en 32 bytes LE, concatenado el varint de la cantidad,
/// sha256, primeros 16 bytes.
///
/// Una instancia de [Negentropy] es una sesión de reconciliación con
/// un conjunto fijo de registros (ver [Negentropy.reiniciar] para
/// reusarla). El espejo Python con la misma semántica y vectores está
/// en banco/negentropy_proto.py.
///
/// Core of the Negentropy V1 binary protocol (NIP-77), with no
/// transport. A message is the version byte 0x61 plus adjacent
/// ranges covering the whole space; each range is a bound, a
/// mode (0 Skip, 1 Fingerprint with 16 bytes, 2 IdList) and its
/// payload. A [Negentropy] instance is one reconciliation
/// session over a fixed set of records.
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'hex.dart';

/// Versión del protocolo Negentropy que habla este núcleo.
///
/// The Negentropy protocol version this core speaks (0x61).
const int versionNegentropy = 0x61;

/// Rango con fingerprint distinto y a lo sumo esta cantidad de
/// registros propios se responde con IdList en vez de partirlo.
///
/// A range whose fingerprint differs and that holds at most
/// this many local records is answered with an IdList instead
/// of being split further.
const int umbralIdListNegentropy = 16;

/// Al partir un rango grande, hasta esta cantidad de subrangos.
///
/// When a large range is split, it becomes at most this many
/// subranges, each with its own fingerprint.
const int cubetasNegentropy = 16;

const int _modoSkip = 0;
const int _modoFingerprint = 1;
const int _modoIdList = 2;
const int _maxInt = 0x7fffffffffffffff;

/// Un registro a reconciliar: timestamp (created_at) + id de 32 bytes.
///
/// One record to reconcile: a timestamp (created_at) plus a
/// 32-byte event id.
class RegistroNegentropy {
  /// Creation time of the event, in Unix seconds.
  final int timestamp;

  /// The 32-byte event id.
  final Uint8List id;

  /// Creates a record from a [timestamp] and a 32-byte [id].
  RegistroNegentropy(this.timestamp, this.id);

  /// Desde id en hex (64 caracteres), como se guarda en el almacén.
  ///
  /// Builds a record from a 64-character hex id, as stored.
  factory RegistroNegentropy.hex(int timestamp, String idHex) {
    if (idHex.length != 64) {
      throw ArgumentError.value(idHex, 'idHex', 'debe tener 64 caracteres');
    }
    return RegistroNegentropy(timestamp, hexABytes(idHex));
  }
}

/// Codifica [n] como varint base128 MSB primero.
///
/// Encodes [n] as a base-128 varint, most significant group
/// first, with the high bit set on every byte but the last.
/// Throws [ArgumentError] when [n] is negative.
Uint8List codificarVarintNegentropy(int n) {
  if (n < 0) throw ArgumentError.value(n, 'n', 'varint negativo');
  final grupos = <int>[n & 0x7f];
  var resto = n >> 7;
  while (resto != 0) {
    grupos.add(resto & 0x7f);
    resto >>= 7;
  }
  final out = Uint8List(grupos.length);
  for (var i = 0; i < grupos.length; i++) {
    final g = grupos[grupos.length - 1 - i];
    out[i] = i < grupos.length - 1 ? g | 0x80 : g;
  }
  return out;
}

/// Fingerprint Negentropy de un conjunto de ids (16 bytes).
///
/// La suma mód 2^256 va en 8 limbs de 32 bits con carry, no con
/// BigInt: armar cada id con 32 shifts/or de BigInt y sumar en
/// 256 bits costaba ~208 ms por NEG-MSG sobre el set máximo de
/// 50.000 registros en el hilo principal (banco/
/// bench_neg_huella.py), y el rate limit deja pasar 20/s: una
/// sola conexión saturaba el relay repitiendo el mensaje inicial.
/// Con limbs cada id son 8 sumas de enteros chicos y el resultado
/// es idéntico (mismos vectores que el espejo Python): NEG-MSG
/// 207,9 -> 11,1 ms de mediana en el mismo banco.
///
/// The 16-byte Negentropy fingerprint of a set of ids: the
/// ids summed modulo 2^256 as little-endian integers, the sum
/// serialized in 32 little-endian bytes followed by the count
/// as a varint, hashed with SHA-256, first 16 bytes kept.
Uint8List huellaNegentropy(Iterable<Uint8List> ids) {
  final suma = Uint32List(8);
  var cantidad = 0;
  for (final id in ids) {
    cantidad++;
    var carry = 0;
    for (var limb = 0; limb < 8; limb++) {
      final base = limb * 4;
      if (base >= id.length && carry == 0) break;
      var palabra = 0;
      for (var i = 3; i >= 0; i--) {
        final pos = base + i;
        palabra = (palabra << 8) | (pos < id.length ? id[pos] : 0);
      }
      final total = suma[limb] + palabra + carry;
      suma[limb] = total & 0xffffffff;
      carry = total >> 32;
    }
  }
  return _huellaDeSuma(suma, cantidad);
}

/// Serializa la suma mód 2^256 (8 limbs LE) + varint de la
/// cantidad y devuelve los primeros 16 bytes del SHA-256.
Uint8List _huellaDeSuma(Uint32List suma, int cantidad) {
  final varint = codificarVarintNegentropy(cantidad);
  final datos = Uint8List(32 + varint.length);
  for (var limb = 0; limb < 8; limb++) {
    final valor = suma[limb];
    datos[limb * 4] = valor & 0xff;
    datos[limb * 4 + 1] = (valor >> 8) & 0xff;
    datos[limb * 4 + 2] = (valor >> 16) & 0xff;
    datos[limb * 4 + 3] = (valor >> 24) & 0xff;
  }
  datos.setRange(32, datos.length, varint);
  return Uint8List.fromList(sha256.convert(datos).bytes.sublist(0, 16));
}

/// Límite superior de un rango. [timestamp] null = infinito.
class _Bound {
  final int? timestamp;
  final Uint8List prefijo;

  _Bound(this.timestamp, [Uint8List? prefijo])
      : prefijo = prefijo ?? Uint8List(0);

  String get clave => '${timestamp ?? -1}:${bytesAHex(prefijo)}';

  /// Orden entre bounds: infinito al final; ante igual timestamp,
  /// prefijo lexicográfico (el más corto primero si es prefijo).
  int comparar(_Bound otro) {
    final a = timestamp, b = otro.timestamp;
    if (a == null || b == null) {
      if (a == b) return _compararBytes(prefijo, otro.prefijo);
      return a == null ? 1 : -1;
    }
    if (a != b) return a.compareTo(b);
    return _compararBytes(prefijo, otro.prefijo);
  }
}

int _compararBytes(List<int> a, List<int> b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return a.length.compareTo(b.length);
}

/// Clave de cubeta de un id de 32 bytes: sus primeros 8 bytes
/// como entero. Solo agrupa candidatos; la igualdad se confirma
/// siempre con [_compararBytes], así una colisión de clave
/// (ids que comparten prefijo) no cambia la semántica.
int _claveId(Uint8List id) {
  var clave = 0;
  for (var i = 7; i >= 0; i--) {
    clave = (clave << 8) | id[i];
  }
  return clave;
}

class _Lector {
  final Uint8List msg;
  int pos = 0;
  _Lector(this.msg);

  int leerVarint() {
    var valor = BigInt.zero;
    for (var i = 0; i < 10; i++) {
      if (pos >= msg.length) {
        throw const FormatException('mensaje truncado (varint)');
      }
      final b = msg[pos++];
      valor = (valor << 7) | BigInt.from(b & 0x7f);
      if (valor > BigInt.from(_maxInt)) {
        throw const FormatException('varint demasiado grande');
      }
      if ((b & 0x80) == 0) return valor.toInt();
    }
    throw const FormatException('varint demasiado largo');
  }

  Uint8List leerBytes(int n, String que) {
    if (pos + n > msg.length) {
      throw FormatException('mensaje truncado ($que)');
    }
    final out = msg.sublist(pos, pos + n);
    pos += n;
    return out;
  }
}

/// Sesión de reconciliación Negentropy V1 sobre un conjunto fijo.
///
/// A Negentropy V1 reconciliation session over a fixed set of
/// records. Create one per session; see [reiniciar] to reuse
/// an instance with the same set.
class Negentropy {
  final List<RegistroNegentropy> _items;

  /// Sumas prefijo de los ids: `_sumas[i]` es la suma mód 2^256
  /// de los ids de `_items[0..i)` en 8 limbs de 32 bits, así la
  /// huella de cualquier rango [desde, hasta) es una resta de
  /// limbs + un SHA-256 chico, O(1) en el tamaño del rango. Sin
  /// esto cada huella sumaba todos los ids del rango en el hilo
  /// principal: repetir el NEG-MSG inicial sobre el set máximo
  /// (50.000) costaba 11,6 ms por mensaje y variar el bound en
  /// cada mensaje (~40.000 ids + partir en cubetas, que suma
  /// todo otra vez) 9,1 ms, repetible 20 veces/s por conexión
  /// (banco/bench_neg_huella.py); un cache por rango no alcanza
  /// porque el bound variable nunca repite rango. Armar las
  /// sumas cuesta una pasada O(n) al crear la sesión (lo que
  /// antes costaba la primera huella, y el NEG-OPEN pagaba dos:
  /// rango entero + cubetas) y 32 bytes por registro retenido,
  /// acotado por el tope de registros por conexión
  /// (limites.dart, maxRegistrosNegPorConexion).
  late final Uint32List _sumas;

  static Uint32List _sumasPrefijo(List<RegistroNegentropy> items) {
    final sumas = Uint32List((items.length + 1) * 8);
    for (var i = 0; i < items.length; i++) {
      final id = items[i].id;
      final antes = i * 8, ahora = (i + 1) * 8;
      var carry = 0;
      for (var limb = 0; limb < 8; limb++) {
        final base = limb * 4;
        final palabra = id[base] |
            (id[base + 1] << 8) |
            (id[base + 2] << 16) |
            (id[base + 3] << 24);
        final total = sumas[antes + limb] + palabra + carry;
        sumas[ahora + limb] = total & 0xffffffff;
        carry = total >> 32;
      }
    }
    return sumas;
  }

  /// Huella del rango [_items] [desde, hasta) en O(1): resta de
  /// sumas prefijo mód 2^256 (borrow entre limbs) + cantidad.
  Uint8List _huellaRango(int desde, int hasta) {
    final suma = Uint32List(8);
    final a = desde * 8, b = hasta * 8;
    var borrow = 0;
    for (var limb = 0; limb < 8; limb++) {
      final diferencia = _sumas[b + limb] - _sumas[a + limb] - borrow;
      suma[limb] = diferencia & 0xffffffff;
      borrow = diferencia < 0 ? 1 : 0;
    }
    return _huellaDeSuma(suma, hasta - desde);
  }

  /// Rangos (desde->hasta) ya enviados como IdList en esta sesión.
  /// Si el par devuelve su IdList de ese rango, ya aprendió lo
  /// nuestro: respondemos Skip y el rango se cierra (sin esto,
  /// responder IdList siempre haría ping-pong infinito, y responder
  /// Skip siempre dejaría al otro sin aprender have/need).
  final Set<String> _idListEnviados = {};

  /// Ordena por (timestamp asc, id asc) y descarta duplicados exactos.
  ///
  /// Sorts [registros] by timestamp, then id, and drops exact
  /// duplicates. Throws [ArgumentError] on a negative timestamp
  /// or an id that is not 32 bytes.
  Negentropy(Iterable<RegistroNegentropy> registros)
      : _items = _preparar(registros) {
    _sumas = _sumasPrefijo(_items);
  }

  /// Registros retenidos por esta sesión (para el tope por
  /// conexión de limites.dart, maxRegistrosNegPorConexion).
  ///
  /// Records retained by this session, for the per-connection
  /// cap in limites.dart.
  int get cantidadRegistros => _items.length;

  static int _compararRegistros(RegistroNegentropy a, RegistroNegentropy b) {
    final porTs = a.timestamp.compareTo(b.timestamp);
    return porTs != 0 ? porTs : _compararBytes(a.id, b.id);
  }

  static List<RegistroNegentropy> _preparar(
      Iterable<RegistroNegentropy> registros) {
    final items = <RegistroNegentropy>[];
    var ordenado = true;
    for (final r in registros) {
      if (r.timestamp < 0) {
        throw ArgumentError.value(r.timestamp, 'timestamp', 'negativo');
      }
      if (r.id.length != 32) {
        throw ArgumentError.value(r.id.length, 'id', 'debe tener 32 bytes');
      }
      final item = RegistroNegentropy(r.timestamp, Uint8List.fromList(r.id));
      // El camino del relay ya viene ORDER BY created_at, id de
      // SQLite: detectar eso al vuelo ahorra reordenar 50.000
      // registros y el set de claves hex para deduplicar que
      // había antes (NEG-OPEN máximo 601,1 -> 174,2 ms de
      // mediana con banco/bench_neg_huella.py, junto con la
      // huella en limbs y hexABytes por nibbles). Si la entrada no
      // viene ordenada se ordena igual que siempre.
      if (ordenado &&
          items.isNotEmpty &&
          _compararRegistros(items.last, item) > 0) {
        ordenado = false;
      }
      items.add(item);
    }
    if (!ordenado) items.sort(_compararRegistros);
    // Duplicados exactos: ya ordenado, quedan adyacentes.
    var escritura = 0;
    for (var lectura = 0; lectura < items.length; lectura++) {
      if (escritura > 0 &&
          _compararRegistros(items[escritura - 1], items[lectura]) == 0) {
        continue;
      }
      items[escritura++] = items[lectura];
    }
    items.length = escritura;
    return items;
  }

  /// Cantidad de registros del conjunto.
  ///
  /// Number of records in the set.
  int get cantidad => _items.length;

  /// Olvida los IdList enviados; permite reusar la instancia en otra
  /// sesión con el mismo conjunto. Normalmente se crea una por sesión.
  ///
  /// Forgets the IdLists already sent, so the instance can be
  /// reused in another session with the same set. Normally one
  /// instance is created per session.
  void reiniciar() => _idListEnviados.clear();

  /// Mensaje inicial: un solo rango hasta infinito con el fingerprint
  /// de todo el conjunto.
  ///
  /// The opening message: a single range up to infinity with
  /// the fingerprint of the whole set.
  Uint8List initiate() => _mensaje(
      [(_Bound(null), _modoFingerprint, _huellaRango(0, _items.length))]);

  /// Procesa un mensaje del par.
  ///
  /// Devuelve la respuesta a enviar (null = nada más que decir, la
  /// reconciliación terminó de este lado), los ids que tenemos y el
  /// par no ([have], para subirle) y los que el par tiene y nosotros
  /// no ([need], para pedirle), aprendidos en este mensaje.
  ///
  /// Versión distinta de 0x61: responde `[0x61]` sin have/need.
  /// Mensaje truncado, modo inválido o bounds fuera de orden:
  /// [FormatException].
  ///
  /// Processes one message from the peer. Returns the reply to
  /// send (null when there is nothing more to say and
  /// reconciliation is done on this side), the ids we have
  /// that the peer lacks ([have], to upload to it) and the ids
  /// the peer has that we lack ([need], to request from it),
  /// as learned from this message. A version byte other than
  /// 0x61 is answered with the single byte 0x61 and empty
  /// have/need. A truncated message, an invalid mode or
  /// out-of-order bounds throw [FormatException].
  ({Uint8List? respuesta, List<Uint8List> have, List<Uint8List> need})
      reconcile(List<int> mensaje) {
    final msg = Uint8List.fromList(mensaje);
    if (msg.isEmpty) {
      throw const FormatException('mensaje vacío');
    }
    if (msg[0] != versionNegentropy) {
      return (
        respuesta: Uint8List.fromList([versionNegentropy]),
        have: <Uint8List>[],
        need: <Uint8List>[]
      );
    }
    if (msg.length == 1) {
      return (respuesta: null, have: <Uint8List>[], need: <Uint8List>[]);
    }

    // Parseo completo antes de responder: un mensaje inválido no
    // deja la sesión a mitad de camino.
    final rangosIn = <(_Bound, _Bound, int, Object?)>[];
    final lector = _Lector(msg)..pos = 1;
    var prevBound = _Bound(0);
    var prevTs = 0;
    while (lector.pos < msg.length) {
      final delta = lector.leerVarint();
      final int? boundTs;
      if (delta == 0) {
        boundTs = null;
      } else {
        if (delta - 1 > _maxInt - prevTs) {
          throw const FormatException('timestamp de bound demasiado grande');
        }
        boundTs = prevTs + delta - 1;
        prevTs = boundTs;
      }
      final largoPrefijo = lector.leerVarint();
      if (largoPrefijo > 32) {
        throw const FormatException('prefijo de id demasiado largo');
      }
      final bound = _Bound(boundTs, lector.leerBytes(largoPrefijo, 'prefijo'));
      if (bound.comparar(prevBound) < 0) {
        throw const FormatException('bounds fuera de orden');
      }
      final modo = lector.leerVarint();
      final Object? payload = switch (modo) {
        _modoSkip => null,
        _modoFingerprint => lector.leerBytes(16, 'fingerprint'),
        _modoIdList => _leerIdList(lector),
        _ => throw FormatException('modo inválido: $modo'),
      };
      rangosIn.add((prevBound, bound, modo, payload));
      prevBound = bound;
      if (boundTs == null && lector.pos < msg.length) {
        throw const FormatException('rangos después del bound infinito');
      }
    }
    if (rangosIn.last.$2.timestamp != null) {
      // NIP-77: sin bound infinito se agrega un Skip implícito.
      rangosIn.add((prevBound, _Bound(null), _modoSkip, null));
    }

    final salida = <(_Bound, int, Uint8List)>[];
    final have = <Uint8List>[];
    final need = <Uint8List>[];
    var todoSkip = true;
    for (final (desdeBound, bound, modo, payload) in rangosIn) {
      final desde = _lowerBound(desdeBound);
      final hasta = _lowerBound(bound);
      switch (modo) {
        case _modoSkip:
          salida.add((bound, _modoSkip, Uint8List(0)));
        case _modoFingerprint:
          todoSkip = false;
          if (_compararBytes(
                  _huellaRango(desde, hasta), payload as Uint8List) ==
              0) {
            salida.add((bound, _modoSkip, Uint8List(0)));
          } else if (hasta - desde <= umbralIdListNegentropy) {
            salida.add((bound, _modoIdList, _payloadIdList(desde, hasta)));
            _idListEnviados.add('${desdeBound.clave}->${bound.clave}');
          } else {
            _partir(desde, hasta, bound, salida);
          }
        case _modoIdList:
          todoSkip = false;
          final suyos = payload as List<Uint8List>;
          // Sin hex y en una pasada: el rango puede cubrir los
          // 50.000 registros propios con un IdList de un solo id
          // ajeno, y armar los sets hex de ambos lados (cada id
          // propio convertido dos veces) costaba 61,9 ms de
          // mediana por NEG-MSG repetido en el hilo principal
          // (banco/bench_neg_idlist.dart; por WS,
          // banco/bench_neg_idlist.py), repetible 20 veces/s.
          // Los suyos únicos (orden de primera aparición, como
          // el need de siempre) van a cubetas por [_claveId] y
          // los propios se prueban contra esas cubetas: have es
          // el propio que no está, need el suyo que ningún
          // propio marcó, y los sets son iguales si y solo si
          // este rango no aportó ni have ni need. El mismo
          // banco baja a 6,2-7,2 ms de mediana (casi todo,
          // copiar los 50.000 ids de have que devuelve la API).
          final unicos = <Uint8List>[];
          final porClave = <int, List<int>>{};
          for (final id in suyos) {
            final cubeta = porClave.putIfAbsent(_claveId(id), () => []);
            if (!cubeta.any((j) => _compararBytes(unicos[j], id) == 0)) {
              cubeta.add(unicos.length);
              unicos.add(id);
            }
          }
          final marcados = List<bool>.filled(unicos.length, false);
          final haveAntes = have.length;
          final needAntes = need.length;
          for (var i = desde; i < hasta; i++) {
            final id = _items[i].id;
            var coincide = false;
            final cubeta = porClave[_claveId(id)];
            if (cubeta != null) {
              for (final j in cubeta) {
                if (_compararBytes(unicos[j], id) == 0) {
                  marcados[j] = true;
                  coincide = true;
                  break;
                }
              }
            }
            if (!coincide) have.add(Uint8List.fromList(id));
          }
          for (var j = 0; j < unicos.length; j++) {
            if (!marcados[j]) need.add(Uint8List.fromList(unicos[j]));
          }
          final clave = '${desdeBound.clave}->${bound.clave}';
          if (have.length == haveAntes && need.length == needAntes) {
            salida.add((bound, _modoSkip, Uint8List(0)));
          } else if (_idListEnviados.contains(clave)) {
            // Ya le mandamos nuestro IdList de este rango: él ya
            // aprendió; Skip cierra el rango.
            salida.add((bound, _modoSkip, Uint8List(0)));
          } else {
            salida.add((bound, _modoIdList, _payloadIdList(desde, hasta)));
            _idListEnviados.add(clave);
          }
      }
    }
    // Si todo lo recibido fue Skip, no hay nada que contestar. Si
    // hubo fingerprint/IdList, la respuesta (aunque sea todo Skip)
    // es la que le avisa al par que esos rangos se resolvieron.
    return (
      respuesta: todoSkip ? null : _mensaje(salida),
      have: have,
      need: need
    );
  }

  List<Uint8List> _leerIdList(_Lector lector) {
    final cantidad = lector.leerVarint();
    if (cantidad > (lector.msg.length - lector.pos) ~/ 32) {
      throw const FormatException('mensaje truncado (idlist)');
    }
    return [for (var i = 0; i < cantidad; i++) lector.leerBytes(32, 'idlist')];
  }

  Uint8List _payloadIdList(int desde, int hasta) {
    final out = BytesBuilder()..add(codificarVarintNegentropy(hasta - desde));
    for (var i = desde; i < hasta; i++) {
      out.add(_items[i].id);
    }
    return out.toBytes();
  }

  /// Parte [desde, hasta) en subrangos con fingerprint.
  void _partir(int desde, int hasta, _Bound boundFinal,
      List<(_Bound, int, Uint8List)> salida) {
    final n = hasta - desde;
    final porCubeta = (n + cubetasNegentropy - 1) ~/ cubetasNegentropy;
    var i = desde;
    while (i < hasta) {
      final j = i + porCubeta > hasta ? hasta : i + porCubeta;
      final bound = j == hasta ? boundFinal : _boundEntre(j);
      salida.add((bound, _modoFingerprint, _huellaRango(i, j)));
      i = j;
    }
  }

  /// Bound mínimo que separa _items[indice - 1] de _items[indice].
  _Bound _boundEntre(int indice) {
    final prev = _items[indice - 1];
    final actual = _items[indice];
    if (actual.timestamp != prev.timestamp) return _Bound(actual.timestamp);
    var i = 0;
    while (actual.id[i] == prev.id[i]) {
      i++;
    }
    return _Bound(actual.timestamp, actual.id.sublist(0, i + 1));
  }

  /// Primer índice cuyo registro es >= [bound].
  int _lowerBound(_Bound bound) {
    var lo = 0, hi = _items.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final r = _items[mid];
      final bts = bound.timestamp;
      final bool menor;
      if (bts == null) {
        menor = true;
      } else if (r.timestamp != bts) {
        menor = r.timestamp < bts;
      } else {
        menor = _compararBytes(
                r.id.sublist(0, bound.prefijo.length), bound.prefijo) <
            0;
      }
      if (menor) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  Uint8List _mensaje(List<(_Bound, int, Uint8List)> rangos) {
    final out = BytesBuilder()..addByte(versionNegentropy);
    var prevTs = 0;
    for (final (bound, modo, payload) in rangos) {
      final ts = bound.timestamp;
      if (ts == null) {
        out.add(codificarVarintNegentropy(0));
      } else {
        out.add(codificarVarintNegentropy(1 + ts - prevTs));
        prevTs = ts;
      }
      out.add(codificarVarintNegentropy(bound.prefijo.length));
      out.add(bound.prefijo);
      out.add(codificarVarintNegentropy(modo));
      out.add(payload);
    }
    return out.toBytes();
  }
}
