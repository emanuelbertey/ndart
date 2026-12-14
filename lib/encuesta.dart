/// NIP-88 Encuestas, parte relay: encuesta kind 1068 (content =
/// pregunta, tags `option` [id alfanumérico, etiqueta] sin
/// repetir, `relay` ws(s) donde se espera la respuesta,
/// `polltype` singlechoice|multiplechoice —sin tag vale
/// singlechoice— y `endsAt` timestamp unix de cierre) y
/// respuesta kind 1018 (un tag `e` a la encuesta y uno o más
/// `response` con el id de opción elegido).
///
/// El relay valida la forma y guarda/difunde; no cuenta votos:
/// el conteo es del cliente (un voto por pubkey, el de mayor
/// created_at dentro del límite, primera response en
/// singlechoice, primera por id en multiplechoice, ids no
/// declarados ignorados). Tampoco se exige que la encuesta
/// referenciada esté en este relay ni que la respuesta llegue
/// antes de `endsAt`: una respuesta puede llegar a un relay
/// donde la encuesta todavía no está, y la spec manda ignorar
/// al contar lo que cae fuera del límite, no rechazarlo.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _idOpcion = RegExp(r'^[A-Za-z0-9]+$');

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// null si no es encuesta/respuesta o si está bien formada.
String? motivoEncuestaInvalida(Evento evento) {
  if (evento.kind == 1068) return _motivoEncuesta(evento);
  if (evento.kind == 1018) return _motivoRespuesta(evento);
  return null;
}

String? _motivoEncuesta(Evento evento) {
  if (evento.content.trim().isEmpty) {
    return 'invalid: encuesta kind 1068 sin pregunta en content '
        '(NIP-88)';
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  final opciones = tags('option');
  if (opciones.length < 2) {
    return 'invalid: encuesta kind 1068 exige al menos dos tags '
        'option (NIP-88)';
  }
  final ids = <String>{};
  for (final t in opciones) {
    if (t.length < 3 || !_idOpcion.hasMatch(t[1]) || t[2].isEmpty) {
      return 'invalid: tag option debe ser ["option", '
          '<id alfanumérico>, <etiqueta>] (NIP-88)';
    }
    if (!ids.add(t[1])) {
      return 'invalid: id de opción repetido en la encuesta '
          '(NIP-88)';
    }
  }

  final relays = <String>{};
  for (final t in tags('relay')) {
    if (t.length < 2 || !_urlRelayValida(t[1])) {
      return 'invalid: tag relay de la encuesta no es URL '
          'ws(s) (NIP-88)';
    }
    if (!relays.add(t[1])) {
      return 'invalid: tag relay repetido en la encuesta '
          '(NIP-88)';
    }
  }

  final tipos = tags('polltype');
  if (tipos.length > 1 ||
      (tipos.isNotEmpty &&
          (tipos.single.length < 2 ||
              !const {'singlechoice', 'multiplechoice'}
                  .contains(tipos.single[1])))) {
    return 'invalid: polltype debe ser singlechoice o '
        'multiplechoice, a lo sumo uno (NIP-88)';
  }

  final cierres = tags('endsAt');
  if (cierres.length > 1) {
    return 'invalid: más de un tag endsAt en la encuesta '
        '(NIP-88)';
  }
  if (cierres.isNotEmpty) {
    final cierre =
        cierres.single.length >= 2 ? int.tryParse(cierres.single[1]) : null;
    if (cierre == null || cierre <= evento.createdAt) {
      return 'invalid: endsAt debe ser timestamp unix posterior '
          'al created_at de la encuesta (NIP-88)';
    }
  }
  return null;
}

String? _motivoRespuesta(Evento evento) {
  final es = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'e') t
  ];
  if (es.length != 1 ||
      es.single.length < 2 ||
      !_hex64.hasMatch(es.single[1])) {
    return 'invalid: respuesta kind 1018 exige exactamente un '
        'tag e con el id hex64 de la encuesta (NIP-88)';
  }
  // Hint de relay del e (posición 3, NIP-10): si viene, ws(s).
  final e = es.single;
  if (e.length >= 3 && e[2].isNotEmpty && !_urlRelayValida(e[2])) {
    return 'invalid: relay hint del tag e de la respuesta no '
        'es ws(s) (NIP-88)';
  }

  final respuestas = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'response') t
  ];
  if (respuestas.isEmpty) {
    return 'invalid: respuesta kind 1018 sin tag response '
        '(NIP-88)';
  }
  for (final t in respuestas) {
    if (t.length < 2 || !_idOpcion.hasMatch(t[1])) {
      return 'invalid: tag response debe ser ["response", '
          '<id de opción alfanumérico>] (NIP-88)';
    }
  }
  return null;
}
