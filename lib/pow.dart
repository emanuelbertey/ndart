/// NIP-13: proof of work. An event's difficulty is the number
/// of leading zero bits in its id (the NIP-01 hash). Mining
/// varies the second value of the `nonce` tag; the third value
/// commits to the target difficulty, so a spammer who mined
/// cheaply and got lucky cannot pass as a high-difficulty
/// miner. The relay may require a minimum; 0 requires nothing.
library;

import 'keys.dart';
import 'event.dart';
import 'hex.dart';

/// Leading zero bits of the hex id. Examples from the spec:
/// `000000000e9d...` is 36, `002f...` is 10. Counting stops
/// at the first non-hex character, returning what was counted
/// so far.
int idDifficulty(String id) {
  var total = 0;
  for (final c in id.codeUnits) {
    final nibble = int.tryParse(String.fromCharCode(c), radix: 16);
    if (nibble == null) return total;
    if (nibble == 0) {
      total += 4;
    } else {
      // Zeros before the first 1 inside the nibble.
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

/// Difficulty committed in the `nonce` tag (its third value),
/// or null when there is no such tag or it commits to nothing.
/// Returns -1 when the committed value is not a valid integer
/// in the range 0 to 256.
int? committedDifficulty(Event event) {
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'nonce') continue;
    if (t.length < 3) return null;
    final d = int.tryParse(t[2]);
    return (d == null || d < 0 || d > 256) ? -1 : d;
  }
  return null;
}

/// Null when the event meets the [minimum] difficulty; a
/// `pow: ...` rejection reason otherwise. A minimum of 0
/// requires nothing (not even a nonce). Above 0 it requires:
/// real difficulty at least [minimum], a `nonce` tag committing
/// to at least [minimum] (anti-luck), and real difficulty at
/// least the committed one (it mined what it promised).
String? powReason(Event event, int minimum) {
  if (minimum <= 0) return null;
  final real = idDifficulty(event.id);
  if (real < minimum) {
    return 'pow: difficulty $real is less than $minimum';
  }
  final committed = committedDifficulty(event);
  if (committed == null) {
    return 'pow: falta dificultad comprometida en tag nonce '
        '(NIP-13), mínimo $minimum';
  }
  if (committed < 0) {
    return 'pow: dificultad comprometida inválida en tag nonce (NIP-13)';
  }
  if (committed < minimum) {
    return 'pow: dificultad comprometida $committed es menor '
        'que $minimum';
  }
  if (real < committed) {
    return 'pow: difficulty $real no alcanza la comprometida '
        '$committed';
  }
  return null;
}

/// Mines an event: varies the nonce until the id has at least
/// [difficulty] leading zero bits, signing only once at the
/// end. The resulting tag is `["nonce", "n", "difficulty"]`
/// with the nonce value and the committed difficulty. Extra
/// [tags] are kept before the nonce tag; [createdAt] defaults
/// to the current time in seconds. Expected work doubles with
/// each extra bit, so keep [difficulty] modest.
Event minePow(NostrKeys keys,
    {required int kind,
    required String content,
    required int difficulty,
    List<List<String>> tags = const [],
    int? createdAt}) {
  final ts = createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  for (var nonce = 0;; nonce++) {
    final withNonce = [
      ...tags,
      ['nonce', '$nonce', '$difficulty'],
    ];
    final id = Event.computeId(keys.publicKey, ts, kind, withNonce, content);
    if (idDifficulty(id) >= difficulty) {
      return Event(
        id: id,
        pubkey: keys.publicKey,
        createdAt: ts,
        kind: kind,
        tags: withNonce,
        content: content,
        sig: keys.sign(hexToBytes(id)),
      );
    }
  }
}
