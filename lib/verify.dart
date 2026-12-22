/// Real BIP-340 Schnorr signature verification, as NIP-01
/// requires for every event the relay accepts.
library;

import 'keys.dart';
import 'curve.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'relay_config.dart';
import 'secp256k1_native.dart';

/// Pubkey to lifted-point cache: lifting x is an expensive
/// modPow and authors repeat across events. Own per-isolate
/// budget: a quarter of the verification_mb cache budget in
/// relay.toml, LRU eviction by bytes (key plus estimated affine
/// point), so a flood of distinct pubkeys cannot grow it without
/// bound (only pubkeys actually on the curve are stored).
final _pubPoints = CacheLruBytes<String, Point>(
  byteBudget: RelayConfig.current.pointBytes,
  estimateBytes: (key, _) => key.length + 160,
);

Point _pubPoint(String pubkeyHex, List<int> pub) {
  final cached = _pubPoints[pubkeyHex];
  if (cached != null) return cached;
  final point = liftX(toInt(pub));
  if (point != null) {
    _pubPoints.save(pubkeyHex, point);
  }
  return point;
}

/// Whether [sigHex] is a valid BIP-340 Schnorr signature of
/// [message32] (32 bytes, the event id in NIP-01) under the
/// x-only public key [pubkeyHex]. Returns false for any
/// malformed input (lengths, hex, r/s out of range, pubkey off
/// the curve) instead of throwing.
/// Bench-only escape hatch: compiled in ONLY when the
/// binary is built with
/// `-DNDART_BENCH_SKIP_SIGNATURE=true`, to measure how
/// much of the ingest ceiling is signature verification.
/// It is not a TOML key, not documented as a feature, and
/// a normally built relay has it false and dead-code
/// eliminated.
const _benchSkipSignature = bool.fromEnvironment('NDART_BENCH_SKIP_SIGNATURE');

bool verifySignature(String pubkeyHex, List<int> message32, String sigHex) {
  if (_benchSkipSignature) return true;
  try {
    if (pubkeyHex.length != 64 || sigHex.length != 128) return false;
    final pub = hexToBytes(pubkeyHex);
    final sig = hexToBytes(sigHex);
    // libsecp256k1 in C when its prebuilt binary is bundled
    // and [crypto] native_secp256k1 allows it; null means
    // unavailable, and the Dart curve below decides.
    if (RelayConfig.current.nativeSecp256k1) {
      final native = nativeVerifySignature(pub, message32, sig);
      if (native != null) return native;
    }
    final r = toInt(sig.sublist(0, 32));
    final s = toInt(sig.sublist(32));
    if (r >= p || s >= n) return false;
    final pubPoint = _pubPoint(pubkeyHex, pub);
    if (pubPoint == null) return false;
    final e =
        toInt(
          taggedHash('BIP0340/challenge', [sig.sublist(0, 32), pub, message32]),
        ) %
        n;
    // R = s·G − e·P in a single pass (Shamir), no affine adds.
    final pointR = multiplyAndAdd(s, generator, (n - e) % n, pubPoint);
    if (pointR == null) return false;
    return pointR.$2.isEven && pointR.$1 == r;
  } catch (_) {
    return false;
  }
}
