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
library;

import 'dart:convert';

import 'cola_salida.dart';
import 'evento.dart';

class TextosEvento {
  TextosEvento(this._evento);

  final Evento _evento;

  /// Codificado recién en la primera entrega: si ninguna
  /// suscripción coincide, no se paga la codificación.
  String? _json;
  var _bytesJson = 0;
  final _porSub = <String, (String, int)>{};

  /// Texto y sus bytes UTF-8 (la cola de salida cuenta bytes y
  /// contar por suscripto cobraría O(suscriptos × tamaño)).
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
