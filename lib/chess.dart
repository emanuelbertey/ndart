/// Relays validate NIP-64 chess events: ensure PGN syntax
/// only; legality is client-side.
///
/// NIP-64, relay side: chess kind 64 with PGN in `content`.
///
/// The spec says the relay MAY validate the PGN and reject
/// invalid notes; the legality of the moves (whether a move
/// can actually be played on the board) is the client's job.
/// Here only the base PGN syntax is validated: one or more
/// games, each with its optional tag section `[Name "value"]`
/// and the movetext closed by the result marker (`*`, `1-0`,
/// `0-1`, `1/2-1/2`). The import format (lenient, made by
/// humans) that the spec says to expect is accepted: `{...}`
/// comments and `;` comments to end of line, nested `(...)`
/// variations, NAG `$n`, glyphs `!?`, move numbers glued to
/// the move (`1.e4`, `3...a6`), castling with zeros (`0-0`)
/// and promotion without `=` (`e8Q`). The `Result` tag, when
/// present, must be a valid result and match the marker that
/// closes the game. The NIP-31 `alt` tag is optional and is
/// neither required nor validated here.
library;

import 'event.dart';

const _results = {'*', '1-0', '0-1', '1/2-1/2'};

final _san = RegExp(
  r'^('
  r'(O-O-O|O-O|0-0-0|0-0)'
  r'|[KQRBN]([a-h]|[1-8]|[a-h][1-8])?x?[a-h][1-8]'
  r'|[a-h]x[a-h][1-8](=?[QRBN])?(e\.p\.)?'
  r'|[a-h][1-8](=?[QRBN])?'
  r'|--'
  r')[+#]?$',
);

final _moveNumber = RegExp(r'^(\d+)(\.+)(\S.*)?$');
final _nag = RegExp(r'^\$\d+$');
final _glyph = RegExp(r'^[!?]{1,2}$');
final _tagName = RegExp(r'^[A-Za-z0-9_]+$');

/// Returns `null` when the event is well formed per NIP-64.
String? invalidChessReason(Event event) {
  if (event.kind != 64) return null;
  final s = event.content;
  if (s.trim().isEmpty) {
    return 'invalid: kind 64 sin PGN en content (NIP-64)';
  }

  var i = 0;
  var games = 0;
  var depth = 0; // open ( variations
  var inMoves = false; // the movetext has already started
  var seenTags = <String>{};
  String? resultTag;

  String? error(String detail) => 'invalid: PGN inválido, $detail (NIP-64)';

  bool isSpace(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

  while (i < s.length) {
    final c = s[i];
    if (isSpace(s.codeUnitAt(i))) {
      i++;
      continue;
    }
    // PGN escape: % at the start of a line discards the line.
    if (c == '%' && (i == 0 || s[i - 1] == '\n')) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    // ; comment to end of line.
    if (c == ';') {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    // { ... } comment, not nested.
    if (c == '{') {
      final close = s.indexOf('}', i + 1);
      if (close < 0) return error('comentario { sin cerrar');
      i = close + 1;
      continue;
    }
    if (c == '}') return error('} sin { que lo abra');
    if (c == '(') {
      if (!inMoves) return error('variante ( antes de las jugadas');
      depth++;
      i++;
      continue;
    }
    if (c == ')') {
      if (depth == 0) return error(') sin ( que lo abra');
      depth--;
      i++;
      continue;
    }
    // Tag pair [Name "value"]: only in the tag section,
    // before the moves of the game.
    if (c == '[') {
      if (inMoves || depth > 0) {
        return error(
          'tag [..] en medio de las jugadas, '
          'falta el resultado de la partida anterior',
        );
      }
      final close = _parseTag(s, i);
      if (close == null) return error('tag [..] mal formado');
      final (name, value) = close.$2;
      if (!seenTags.add(name)) {
        return error('tag $name repetido en la partida');
      }
      if (name == 'Result') {
        if (!_results.contains(value)) {
          return error('tag Result "$value" no es un resultado');
        }
        resultTag = value;
      }
      i = close.$1;
      continue;
    }
    if (c == ']') return error('] sin [ que lo abra');

    // Movetext token: up to whitespace or a delimiter.
    var j = i;
    while (j < s.length &&
        !isSpace(s.codeUnitAt(j)) &&
        !'(){};[]'.contains(s[j])) {
      j++;
    }
    var token = s.substring(i, j);
    i = j;
    inMoves = true;

    if (_results.contains(token)) {
      if (depth > 0) {
        return error('resultado $token dentro de una variante');
      }
      if (resultTag != null && resultTag != token) {
        return error(
          'tag Result "$resultTag" no coincide '
          'con el marcador $token',
        );
      }
      games++;
      inMoves = false;
      seenTags = <String>{};
      resultTag = null;
      continue;
    }
    if (_nag.hasMatch(token) || _glyph.hasMatch(token)) continue;
    // Move number, alone (1. / 3...) or glued (1.e4).
    final number = _moveNumber.firstMatch(token);
    if (number != null && number.group(2)!.length <= 3) {
      if (int.parse(number.group(1)!) == 0) {
        return error('número de jugada 0');
      }
      final rest = number.group(3);
      if (rest == null) continue;
      token = rest;
      if (_results.contains(token)) {
        return error('resultado $token pegado al número de jugada');
      }
    }
    // Annotation glyph glued to the move (e4!, Nf3?!).
    final withoutGlyph = token.replaceFirst(RegExp(r'[!?]{1,2}$'), '');
    if (!_san.hasMatch(withoutGlyph)) {
      return error('jugada "$token" no es SAN válido');
    }
  }

  if (depth > 0) return error('variante ( sin cerrar');
  if (inMoves) {
    return error(
      'partida sin marcador de resultado '
      '(*, 1-0, 0-1, 1/2-1/2)',
    );
  }
  if (seenTags.isNotEmpty) {
    return error('sección de tags sin partida detrás');
  }
  if (games == 0) return error('sin ninguna partida');
  return null;
}

/// Parses `[Name "value"]` starting at [start] (the `[`).
/// Returns (index past the `]`, (name, value)) or null.
(int, (String, String))? _parseTag(String s, int start) {
  var i = start + 1;
  void skipSpaces() {
    while (i < s.length && (s[i] == ' ' || s[i] == '\t')) {
      i++;
    }
  }

  skipSpaces();
  final nameStart = i;
  while (i < s.length && !' \t"]'.contains(s[i])) {
    i++;
  }
  final name = s.substring(nameStart, i);
  if (!_tagName.hasMatch(name)) return null;
  skipSpaces();
  if (i >= s.length || s[i] != '"') return null;
  i++;
  final value = StringBuffer();
  while (i < s.length && s[i] != '"') {
    if (s[i] == '\n') return null;
    if (s[i] == r'\' && i + 1 < s.length) {
      i++;
    }
    value.write(s[i]);
    i++;
  }
  if (i >= s.length) return null;
  i++; // closing quote
  skipSpaces();
  if (i >= s.length || s[i] != ']') return null;
  return (i + 1, (name, value.toString()));
}
