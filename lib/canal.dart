/// NIP-28 Chat público, parte relay: creación de canal kind 40
/// y metadata kind 41 (content = JSON con `name`/`about`/
/// `picture`; la 41 lleva un tag `e` al evento de creación),
/// mensaje kind 42 (tag `e` al canal con marcador `root` y, si
/// responde a otro mensaje, un segundo `e` con marcador
/// `reply`), ocultar mensaje kind 43 (tag `e` al mensaje) y
/// silenciar usuario kind 44 (tag `p`); en 43/44 el content es
/// JSON con `reason` opcional.
///
/// El relay valida la forma y guarda/difunde; no decide quién
/// puede renombrar el canal ni a quién se le hace caso al
/// ocultar/silenciar (creador del canal, autor del mensaje): eso
/// es del cliente, que es quien conoce el canal completo. Tampoco
/// se exige que el canal/mensaje referenciado esté en este relay:
/// puede llegar por otro y la referencia tiene que seguir
/// sirviendo para filtrar por `#e`/`#p`.
library;

import 'dart:convert';

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Hint de relay de un tag e/p (posición 3): vacío o ws(s).
bool _hintValido(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || _urlRelayValida(tag[2]);

/// Content JSON objeto de canal (40/41): `name` no vacío,
/// `about`/`picture` string si vienen, picture http(s) si no
/// está vacía. Claves extra se toleran (compatibilidad futura).
String? _motivoMetadata(Evento evento) {
  Object? decodificado;
  try {
    decodificado = jsonDecode(evento.content);
  } on FormatException {
    return 'invalid: content del canal kind ${evento.kind} no '
        'es JSON (NIP-28)';
  }
  if (decodificado is! Map) {
    return 'invalid: content del canal kind ${evento.kind} debe '
        'ser un objeto JSON (NIP-28)';
  }
  final nombre = decodificado['name'];
  if (nombre is! String || nombre.trim().isEmpty) {
    return 'invalid: canal kind ${evento.kind} sin name no '
        'vacío en el JSON (NIP-28)';
  }
  final about = decodificado['about'];
  if (about != null && about is! String) {
    return 'invalid: about del canal kind ${evento.kind} debe '
        'ser string (NIP-28)';
  }
  final picture = decodificado['picture'];
  if (picture != null && picture is! String) {
    return 'invalid: picture del canal kind ${evento.kind} debe '
        'ser string (NIP-28)';
  }
  if (picture is String && picture.isNotEmpty) {
    final uri = Uri.tryParse(picture);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return 'invalid: picture del canal kind ${evento.kind} no '
          'es URL http(s) (NIP-28)';
    }
  }
  return null;
}

/// Content de 43/44: vacío o JSON objeto con `reason` string.
String? _motivoRazon(Evento evento) {
  if (evento.content.trim().isEmpty) return null;
  Object? decodificado;
  try {
    decodificado = jsonDecode(evento.content);
  } on FormatException {
    return 'invalid: content kind ${evento.kind} no es JSON '
        '(NIP-28)';
  }
  if (decodificado is! Map) {
    return 'invalid: content kind ${evento.kind} debe ser un '
        'objeto JSON (NIP-28)';
  }
  final razon = decodificado['reason'];
  if (razon != null && razon is! String) {
    return 'invalid: reason kind ${evento.kind} debe ser string '
        '(NIP-28)';
  }
  return null;
}

/// Un solo tag e hex64 con hint válido (41 y 43).
String? _motivoUnE(Evento evento, String que) {
  final es = _tags(evento, 'e');
  if (es.length != 1 ||
      es.single.length < 2 ||
      !_hex64.hasMatch(es.single[1])) {
    return 'invalid: kind ${evento.kind} exige exactamente un '
        'tag e con el id hex64 $que (NIP-28)';
  }
  if (!_hintValido(es.single)) {
    return 'invalid: relay hint del tag e kind ${evento.kind} '
        'no es ws(s) (NIP-28)';
  }
  return null;
}

String? _motivoMensaje(Evento evento) {
  if (evento.content.trim().isEmpty) {
    return 'invalid: mensaje de canal kind 42 sin content '
        '(NIP-28)';
  }
  final es = _tags(evento, 'e');
  final raices = [
    for (final t in es)
      if (t.length >= 4 && t[3] == 'root') t
  ];
  final respuestas = [
    for (final t in es)
      if (t.length >= 4 && t[3] == 'reply') t
  ];
  if (raices.length != 1 ||
      respuestas.length > 1 ||
      es.length != raices.length + respuestas.length) {
    return 'invalid: mensaje kind 42 exige un tag e root al '
        'canal y a lo sumo un e reply (NIP-28)';
  }
  for (final t in es) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag e del mensaje kind 42 no es id '
          'hex64 (NIP-28)';
    }
    if (!_hintValido(t)) {
      return 'invalid: relay hint del tag e kind 42 no es '
          'ws(s) (NIP-28)';
    }
  }
  if (respuestas.isNotEmpty && respuestas.single[1] == raices.single[1]) {
    return 'invalid: el e reply del mensaje kind 42 no puede '
        'ser el canal (NIP-28)';
  }
  for (final t in _tags(evento, 'p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1]) || !_hintValido(t)) {
      return 'invalid: tag p del mensaje kind 42 no es pubkey '
          'hex64 con hint ws(s) (NIP-28)';
    }
  }
  return null;
}

/// null si no es evento de canal o si está bien formado.
String? motivoCanalInvalido(Evento evento) {
  switch (evento.kind) {
    case 40:
      return _motivoMetadata(evento);
    case 41:
      return _motivoMetadata(evento) ??
          _motivoUnE(evento, 'de la creación del canal');
    case 42:
      return _motivoMensaje(evento);
    case 43:
      return _motivoUnE(evento, 'del mensaje a ocultar') ??
          _motivoRazon(evento);
    case 44:
      final ps = _tags(evento, 'p');
      if (ps.length != 1 ||
          ps.single.length < 2 ||
          !_hex64.hasMatch(ps.single[1]) ||
          !_hintValido(ps.single)) {
        return 'invalid: kind 44 exige exactamente un tag p con '
            'la pubkey hex64 a silenciar (NIP-28)';
      }
      return _motivoRazon(evento);
    default:
      return null;
  }
}
