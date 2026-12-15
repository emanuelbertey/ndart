/// Texto `["EVENT",subId,evento]` para difusión en vivo: el
/// evento se codifica una sola vez y por subId distinto solo se
/// concatena el prefijo, como ya hace el REQ con los textos que
/// arma SQLite. Antes cada subId distinto pagaba el
/// `jsonEncode(['EVENT', subId, evento.aJson()])` entero: con
/// 1.000 conexiones cada una con su subId (el tope) y un evento
/// de 2 KB eran 31,4 ms de hilo principal por evento difundido,
/// 142 ms con 10 KB; con prefijo, 0,8 y 1,7 ms
/// (banco/bench_difusion_subids.dart, mediana de 7 rondas).
/// El texto y los bytes UTF-8 por subId quedan cacheados: el
/// mismo subId en muchas conexiones reusa la misma cadena.
///
/// The `["EVENT",subId,event]` text for live broadcast: the
/// event is encoded only once and, for each distinct subId,
/// only the prefix is concatenated, just as REQ already does
/// with the texts SQLite builds. Before, each distinct subId
/// paid for the whole
/// `jsonEncode(['EVENT', subId, evento.aJson()])`: with 1,000
/// connections each with its own subId (the cap) and a 2 KB
/// event that was 31.4 ms of main thread per broadcast event,
/// 142 ms with 10 KB; with the prefix, 0.8 and 1.7 ms
/// (banco/bench_difusion_subids.dart, median of 7 rounds).
/// The text and the UTF-8 bytes per subId are cached: the same
/// subId on many connections reuses the same string.
library;

import 'dart:convert';

import 'cola_salida.dart';
import 'evento.dart';

/// Textos de difusión de un evento, uno por subId, armados
/// una sola vez y reusados en cada conexión que lo recibe.
///
/// Broadcast texts for one event, one per subId, built only
/// once and reused on every connection that receives it.
class TextosEvento {
  /// Crea los textos para [evento]; todavía no codifica nada.
  ///
  /// Creates the texts for [evento]; nothing is encoded yet.
  TextosEvento(this._evento);

  final Evento _evento;

  /// Codificado recién en la primera entrega: si ninguna
  /// suscripción coincide, no se paga la codificación.
  ///
  /// Encoded only on the first delivery: if no subscription
  /// matches, the encoding is never paid for.
  String? _json;
  var _bytesJson = 0;
  final _porSub = <String, (String, int)>{};

  /// Texto y sus bytes UTF-8 (la cola de salida cuenta bytes y
  /// contar por suscripto cobraría O(suscriptos × tamaño)).
  ///
  /// The text for [subId] and its UTF-8 byte count (the output
  /// queue counts bytes, and counting per subscriber would
  /// cost O(subscribers × size)). The first call for a subId
  /// builds and caches it; later calls reuse the cached pair.
  (String, int) para(String subId) => _porSub.putIfAbsent(subId, () {
        var json = _json;
        if (json == null) {
          json = _json = jsonEncode(_evento.aJson());
          _bytesJson = largoUtf8(json);
        }
        final prefijo = '["EVENT",${jsonEncode(subId)},';
        return ('$prefijo$json]', largoUtf8(prefijo) + _bytesJson + 1);
      });
}
