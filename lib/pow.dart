/// NIP-13: prueba de trabajo. La dificultad de un evento es la
/// cantidad de bits cero iniciales de su id (hash NIP-01). Se
/// mina variando el segundo valor del tag `nonce`; el tercero
/// compromete la dificultad buscada, para que un spammer que
/// minó barato y tuvo suerte no pase por minero de dificultad
/// alta. El relay puede exigir una mínima; 0 = no exige nada.
///
/// NIP-13: proof of work. An event's difficulty is the number
/// of leading zero bits in its id (the NIP-01 hash). Mining
/// varies the second value of the `nonce` tag; the third value
/// commits to the target difficulty, so a spammer who mined
/// cheaply and got lucky cannot pass as a high-difficulty
/// miner. The relay may require a minimum; 0 requires nothing.
library;

import 'claves.dart';
import 'evento.dart';
import 'hex.dart';

/// Bits cero iniciales del id hex. Ejemplos de la spec:
/// `000000000e9d...` -> 36, `002f...` -> 10.
///
/// Leading zero bits of the hex id. Examples from the spec:
/// `000000000e9d...` is 36, `002f...` is 10. Counting stops
/// at the first non-hex character, returning what was counted
/// so far.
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
///
/// Difficulty committed in the `nonce` tag (its third value),
/// or null when there is no such tag or it commits to nothing.
/// Returns -1 when the committed value is not a valid integer
/// in the range 0 to 256.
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
///
/// Null when the event meets the [minima] difficulty; a
/// `pow: ...` rejection reason otherwise. A minimum of 0
/// requires nothing (not even a nonce). Above 0 it requires:
/// real difficulty at least [minima], a `nonce` tag committing
/// to at least [minima] (anti-luck), and real difficulty at
/// least the committed one (it mined what it promised).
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
///
/// Mines an event: varies the nonce until the id has at least
/// [dificultad] leading zero bits, signing only once at the
/// end. The resulting tag is `["nonce", "n", "difficulty"]`
/// with the nonce value and the committed difficulty. Extra
/// [tags] are kept before the nonce tag; [createdAt] defaults
/// to the current time in seconds. Expected work doubles with
/// each extra bit, so keep [dificultad] modest.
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
