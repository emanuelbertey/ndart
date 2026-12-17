/// Bytes `["EVENT",subId,evento]` para difusión en vivo: el
/// evento se codifica una sola vez y por subId distinto solo se
/// arma el prefijo, como ya hace el REQ con los textos que
/// arma SQLite. Antes cada subId distinto pagaba el
/// `jsonEncode(['EVENT', subId, evento.toJson()])` entero: con
/// 1.000 conexiones cada una con su subId (el tope) y un evento
/// de 2 KB eran 31,4 ms de hilo principal por evento difundido,
/// 142 ms con 10 KB; con prefijo, 0,8 y 1,7 ms
/// (banco/bench_difusion_subids.dart, mediana de 7 rondas).
/// Los bytes UTF-8 por subId quedan cacheados y se comparten
/// entre conexiones: antes se cacheaba el texto, pero la bomba
/// de cada conexión hacía su propio `utf8.encode` del mismo
/// texto (~27 ms por 1.000 codificaciones de 10 KB), así que
/// 90 suscriptores con el mismo subId pagaban 90 veces la
/// misma codificación por evento (banco/bench_difusion_utf8.py:
/// 40 kind 1 de 10 KB a 90 subs, mediana hasta el último OK
/// 356 ms antes y 306 ms compartiendo los bytes).
///
/// The `["EVENT",subId,event]` bytes for live broadcast: the
/// event is encoded only once and, for each distinct subId,
/// only the prefix is built, just as REQ already does with the
/// texts SQLite builds. Before, each distinct subId paid for
/// the whole `jsonEncode(['EVENT', subId, evento.toJson()])`:
/// with 1,000 connections each with its own subId (the cap)
/// and a 2 KB event that was 31.4 ms of main thread per
/// broadcast event, 142 ms with 10 KB; with the prefix, 0.8
/// and 1.7 ms (banco/bench_difusion_subids.dart, median of 7
/// rounds). The UTF-8 bytes per subId are cached and shared
/// across connections: before, the text was cached but each
/// connection's pump ran its own `utf8.encode` of the same
/// text (about 27 ms per 1,000 encodings of 10 KB), so 90
/// subscribers with the same subId paid for the same encoding
/// 90 times per event (banco/bench_difusion_utf8.py).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'event.dart';

/// Bytes de difusión de un evento, uno por subId, armados
/// una sola vez y reusados en cada conexión que lo recibe.
/// No mutar los bytes devueltos: son los mismos para todos
/// los suscriptores con ese subId.
///
/// Broadcast bytes for one event, one per subId, built only
/// once and reused on every connection that receives it. Do
/// not mutate the returned bytes: they are the same for every
/// subscriber with that subId.
class TextosEvento {
  /// Crea los textos para [evento]; todavía no codifica nada.
  ///
  /// Creates the texts for [evento]; nothing is encoded yet.
  TextosEvento(this._evento);

  final Event _evento;

  /// Codificado recién en la primera entrega: si ninguna
  /// suscripción coincide, no se paga la codificación.
  ///
  /// Encoded only on the first delivery: if no subscription
  /// matches, the encoding is never paid for.
  Uint8List? _bytesJson;
  final _porSub = <String, Uint8List>{};

  /// Bytes UTF-8 del `["EVENT",subId,evento]`, ya contados
  /// por su largo para la cola de salida (contar por
  /// suscripto cobraría O(suscriptos × tamaño)). La primera
  /// llamada por subId los arma y cachea; las demás reusan
  /// los mismos bytes.
  ///
  /// The UTF-8 bytes of `["EVENT",subId,event]`, counted by
  /// their length for the output queue (counting per
  /// subscriber would cost O(subscribers × size)). The first
  /// call for a subId builds and caches them; later calls
  /// reuse the same bytes.
  Uint8List para(String subId) => _porSub.putIfAbsent(subId, () {
        var bytesJson = _bytesJson;
        if (bytesJson == null) {
          bytesJson = _bytesJson = utf8.encode(jsonEncode(_evento.toJson()));
        }
        final prefijo = utf8.encode('["EVENT",${jsonEncode(subId)},');
        return (BytesBuilder(copy: false)
              ..add(prefijo)
              ..add(bytesJson)
              ..addByte(0x5D)) // ']'
            .takeBytes();
      });
}
