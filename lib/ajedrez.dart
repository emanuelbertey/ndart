/// Relays validate NIP-64 chess events: ensure PGN syntax only; legality is client-side.
/// NIP-64, parte relay: ajedrez kind 64 con PGN en content.
///
/// La spec dice que el relay MAY validar el PGN y rechazar
/// notas inválidas; la legalidad de las jugadas (que la
/// jugada se pueda hacer en el tablero) es del cliente, acá
/// se valida la sintaxis de la base PGN: una o más partidas,
/// cada una con su sección opcional de tags `[Nombre "valor"]`
/// y el texto de jugadas cerrado por el marcador de resultado
/// (`*`, `1-0`, `0-1`, `1/2-1/2`). Se acepta el formato de
/// importación (laxo, hecho por humanos) que la spec pide
/// esperar: comentarios `{...}` y `;` hasta fin de línea,
/// variantes `(...)` anidadas, NAG `$n`, glifos `!?`, número
/// de jugada pegado (`1.e4`, `3...a6`), enroque con ceros
/// (`0-0`) y promoción sin `=` (`e8Q`). El tag `Result`, si
/// viene, tiene que ser un resultado válido y coincidir con
/// el marcador que cierra la partida. El tag `alt` de NIP-31
/// es opcional y no se exige ni se valida acá.
library;

import 'evento.dart';

const _resultados = {'*', '1-0', '0-1', '1/2-1/2'};

final _san = RegExp(r'^('
    r'(O-O-O|O-O|0-0-0|0-0)'
    r'|[KQRBN]([a-h]|[1-8]|[a-h][1-8])?x?[a-h][1-8]'
    r'|[a-h]x[a-h][1-8](=?[QRBN])?(e\.p\.)?'
    r'|[a-h][1-8](=?[QRBN])?'
    r'|--'
    r')[+#]?$');

final _numeroJugada = RegExp(r'^(\d+)(\.+)(\S.*)?$');
final _nag = RegExp(r'^\$\d+$');
final _glifo = RegExp(r'^[!?]{1,2}$');
final _nombreTag = RegExp(r'^[A-Za-z0-9_]+$');

/// null si el evento está bien formado según NIP-64.
String? motivoAjedrezInvalido(Evento evento) {
  if (evento.kind != 64) return null;
  final s = evento.content;
  if (s.trim().isEmpty) {
    return 'invalid: kind 64 sin PGN en content (NIP-64)';
  }

  var i = 0;
  var partidas = 0;
  var profundidad = 0; // variantes ( abiertas
  var enJugadas = false; // ya empezó el texto de jugadas
  var tagsVistos = <String>{};
  String? resultadoTag;

  String? error(String detalle) => 'invalid: PGN inválido, $detalle (NIP-64)';

  bool esEspacio(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

  while (i < s.length) {
    final c = s[i];
    if (esEspacio(s.codeUnitAt(i))) {
      i++;
      continue;
    }
    // Escape PGN: % al principio de línea descarta la línea.
    if (c == '%' && (i == 0 || s[i - 1] == '\n')) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    // Comentario ; hasta fin de línea.
    if (c == ';') {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    // Comentario { ... } sin anidar.
    if (c == '{') {
      final cierre = s.indexOf('}', i + 1);
      if (cierre < 0) return error('comentario { sin cerrar');
      i = cierre + 1;
      continue;
    }
    if (c == '}') return error('} sin { que lo abra');
    if (c == '(') {
      if (!enJugadas) return error('variante ( antes de las jugadas');
      profundidad++;
      i++;
      continue;
    }
    if (c == ')') {
      if (profundidad == 0) return error(') sin ( que lo abra');
      profundidad--;
      i++;
      continue;
    }
    // Par de tag [Nombre "valor"]: solo en la sección de
    // tags, antes de las jugadas de la partida.
    if (c == '[') {
      if (enJugadas || profundidad > 0) {
        return error('tag [..] en medio de las jugadas, '
            'falta el resultado de la partida anterior');
      }
      final cierre = _finTag(s, i);
      if (cierre == null) return error('tag [..] mal formado');
      final (nombre, valor) = cierre.$2;
      if (!tagsVistos.add(nombre)) {
        return error('tag $nombre repetido en la partida');
      }
      if (nombre == 'Result') {
        if (!_resultados.contains(valor)) {
          return error('tag Result "$valor" no es un resultado');
        }
        resultadoTag = valor;
      }
      i = cierre.$1;
      continue;
    }
    if (c == ']') return error('] sin [ que lo abra');

    // Token de jugadas: hasta espacio o delimitador.
    var j = i;
    while (j < s.length &&
        !esEspacio(s.codeUnitAt(j)) &&
        !'(){};[]'.contains(s[j])) {
      j++;
    }
    var token = s.substring(i, j);
    i = j;
    enJugadas = true;

    if (_resultados.contains(token)) {
      if (profundidad > 0) {
        return error('resultado $token dentro de una variante');
      }
      if (resultadoTag != null && resultadoTag != token) {
        return error('tag Result "$resultadoTag" no coincide '
            'con el marcador $token');
      }
      partidas++;
      enJugadas = false;
      tagsVistos = <String>{};
      resultadoTag = null;
      continue;
    }
    if (_nag.hasMatch(token) || _glifo.hasMatch(token)) continue;
    // Número de jugada, solo (1. / 3...) o pegado (1.e4).
    final numero = _numeroJugada.firstMatch(token);
    if (numero != null && numero.group(2)!.length <= 3) {
      if (int.parse(numero.group(1)!) == 0) {
        return error('número de jugada 0');
      }
      final resto = numero.group(3);
      if (resto == null) continue;
      token = resto;
      if (_resultados.contains(token)) {
        return error('resultado $token pegado al número de jugada');
      }
    }
    // Glifo de anotación pegado a la jugada (e4!, Nf3?!).
    final sinGlifo = token.replaceFirst(RegExp(r'[!?]{1,2}$'), '');
    if (!_san.hasMatch(sinGlifo)) {
      return error('jugada "$token" no es SAN válido');
    }
  }

  if (profundidad > 0) return error('variante ( sin cerrar');
  if (enJugadas) {
    return error('partida sin marcador de resultado '
        '(*, 1-0, 0-1, 1/2-1/2)');
  }
  if (tagsVistos.isNotEmpty) {
    return error('sección de tags sin partida detrás');
  }
  if (partidas == 0) return error('sin ninguna partida');
  return null;
}

/// Parsea `[Nombre "valor"]` desde [inicio] (la `[`).
/// Devuelve (índice tras la `]`, (nombre, valor)) o null.
(int, (String, String))? _finTag(String s, int inicio) {
  var i = inicio + 1;
  void espacios() {
    while (i < s.length && (s[i] == ' ' || s[i] == '\t')) {
      i++;
    }
  }

  espacios();
  final desdeNombre = i;
  while (i < s.length && !' \t"]'.contains(s[i])) {
    i++;
  }
  final nombre = s.substring(desdeNombre, i);
  if (!_nombreTag.hasMatch(nombre)) return null;
  espacios();
  if (i >= s.length || s[i] != '"') return null;
  i++;
  final valor = StringBuffer();
  while (i < s.length && s[i] != '"') {
    if (s[i] == '\n') return null;
    if (s[i] == r'\' && i + 1 < s.length) {
      i++;
    }
    valor.write(s[i]);
    i++;
  }
  if (i >= s.length) return null;
  i++; // comilla de cierre
  espacios();
  if (i >= s.length || s[i] != ']') return null;
  return (i + 1, (nombre, valor.toString()));
}
