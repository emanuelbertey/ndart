/// NIP-13: prueba de trabajo. La dificultad de un evento es la
/// cantidad de bits cero iniciales de su id (hash NIP-01). Se
/// mina variando el segundo valor del tag `nonce`; el tercero
/// compromete la dificultad buscada, para que un spammer que
/// minó barato y tuvo suerte no pase por minero de dificultad
/// alta. El relay puede exigir una mínima; 0 = no exige nada.
library;

import 'claves.dart';
import 'evento.dart';
import 'hex.dart';

/// Bits cero iniciales del id hex. Ejemplos de la spec:
/// `000000000e9d...` -> 36, `002f...` -> 10.
int dificultadId(String id) {
  var total = 0;
  for (final c in id.codeUnits) {
    final nibble = int.tryParse(String.fromCharCode(c), radix: 16);
    if (nibble == null) return total;
    if (nibble == 0) {
      total += 4;
    } else {
      // Ceros antes del primer 1 dentro del nibble.
      total += nibble >= 8
          ? 0
          : nibble >= 4
              ? 1
              : nibble >= 2
                  ? 2
                  : 3;
      break;
    }
  }
  return total;
}

/// Dificultad comprometida en el tag `nonce` (tercer valor), o
/// null si no hay tag o no compromete. -1 si compromete algo
/// que no es un entero válido.
int? dificultadComprometida(Evento evento) {
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'nonce') continue;
    if (t.length < 3) return null;
    final d = int.tryParse(t[2]);
    return (d == null || d < 0 || d > 256) ? -1 : d;
  }
  return null;
}

/// null si el evento cumple la dificultad [minima]; motivo
/// `pow: ...` si no. Con minima 0 no se exige nada (ni nonce).
/// Con minima > 0 se exige: dificultad real >= minima, tag
/// nonce con compromiso >= minima (anti-suerte) y dificultad
/// real >= compromiso (cumplió lo que prometió minar).
String? motivoPow(Evento evento, int minima) {
  if (minima <= 0) return null;
  final real = dificultadId(evento.id);
  if (real < minima) {
    return 'pow: difficulty $real is less than $minima';
  }
  final comprometida = dificultadComprometida(evento);
  if (comprometida == null) {
    return 'pow: falta dificultad comprometida en tag nonce '
        '(NIP-13), mínimo $minima';
  }
  if (comprometida < 0) {
    return 'pow: dificultad comprometida inválida en tag nonce (NIP-13)';
  }
  if (comprometida < minima) {
    return 'pow: dificultad comprometida $comprometida es menor '
        'que $minima';
  }
  if (real < comprometida) {
    return 'pow: difficulty $real no alcanza la comprometida '
        '$comprometida';
  }
  return null;
}

/// Mina un evento: varía el nonce hasta que el id tenga al
/// menos [dificultad] bits cero iniciales y firma una sola vez
/// al final. El tag queda `["nonce", "<n>", "<dificultad>"]`.
Evento minarPow(ClavesNostr claves,
    {required int kind,
    required String content,
    required int dificultad,
    List<List<String>> tags = const [],
    int? createdAt}) {
  final ts = createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  for (var nonce = 0;; nonce++) {
    final conNonce = [
      ...tags,
      ['nonce', '$nonce', '$dificultad'],
    ];
    final id = Evento.calcularId(claves.publica, ts, kind, conNonce, content);
    if (dificultadId(id) >= dificultad) {
      return Evento(
        id: id,
        pubkey: claves.publica,
        createdAt: ts,
        kind: kind,
        tags: conNonce,
        content: content,
        sig: claves.firmar(hexABytes(id)),
      );
    }
  }
}
