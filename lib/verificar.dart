/// Verificación de firma BIP-340, real.
///
/// Real BIP-340 Schnorr signature verification, as NIP-01
/// requires for every event the relay accepts.
library;

import 'claves.dart';
import 'curva.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'config_relay.dart';

/// Caché pubkey -> punto levantado: levantarX es un modPow caro y
/// los autores se repiten entre eventos. Presupuesto propio por
/// isolate: cuarto de [cache] verification_mb en relay.toml,
/// desalojo LRU por bytes (clave + punto afín estimado), así una
/// lluvia de pubkeys distintas no la infla sin límite (solo se
/// guardan las que sí están en la curva).
///
/// Pubkey to lifted-point cache: lifting x is an expensive
/// modPow and authors repeat across events. Own per-isolate
/// budget: a quarter of the verification_mb cache budget in
/// relay.toml, LRU eviction by bytes (key plus estimated affine
/// point), so a flood of distinct pubkeys cannot grow it without
/// bound (only pubkeys actually on the curve are stored).
final _puntosPub = CacheLruBytes<String, Punto>(
  presupuestoBytes: ConfigRelay.actual.bytesPuntos,
  estimarBytes: (clave, _) => clave.length + 160,
);

Punto _puntoPub(String pubkeyHex, List<int> pub) {
  final guardado = _puntosPub[pubkeyHex];
  if (guardado != null) return guardado;
  final punto = levantarX(aEntero(pub));
  if (punto != null) {
    _puntosPub.guardar(pubkeyHex, punto);
  }
  return punto;
}

/// ¿[sigHex] es una firma Schnorr BIP-340 válida de [mensaje32]
/// (32 bytes, el id del evento en NIP-01) para la clave pública
/// x-only [pubkeyHex]? Devuelve false ante cualquier entrada
/// malformada (largos, hex, r/s fuera de rango, pubkey fuera de
/// la curva) en vez de lanzar.
///
/// Whether [sigHex] is a valid BIP-340 Schnorr signature of
/// [mensaje32] (32 bytes, the event id in NIP-01) under the
/// x-only public key [pubkeyHex]. Returns false for any
/// malformed input (lengths, hex, r/s out of range, pubkey off
/// the curve) instead of throwing.
bool verificarFirma(String pubkeyHex, List<int> mensaje32, String sigHex) {
  try {
    if (pubkeyHex.length != 64 || sigHex.length != 128) return false;
    final pub = hexABytes(pubkeyHex);
    final sig = hexABytes(sigHex);
    final r = aEntero(sig.sublist(0, 32));
    final s = aEntero(sig.sublist(32));
    if (r >= p || s >= n) return false;
    final puntoPub = _puntoPub(pubkeyHex, pub);
    if (puntoPub == null) return false;
    final e = aEntero(hashEtiquetado(
            'BIP0340/challenge', [sig.sublist(0, 32), pub, mensaje32])) %
        n;
    // R = s·G − e·P en una pasada (Shamir), sin sumar en afín.
    // R = s·G − e·P in a single pass (Shamir), no affine adds.
    final puntoR = multiplicarYSumar(s, generador, (n - e) % n, puntoPub);
    if (puntoR == null) return false;
    return puntoR.$2.isEven && puntoR.$1 == r;
  } catch (_) {
    return false;
  }
}
