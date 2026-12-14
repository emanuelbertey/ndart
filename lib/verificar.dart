/// Verificación de firma BIP-340, real.
library;

import 'claves.dart';
import 'curva.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'config_relay.dart';

/// Caché pubkey -> punto levantado: levantarX es un modPow caro y
/// los autores se repiten entre eventos. Presupuesto propio por
/// isolate: cuarto de [cache] verificacion_mb en relay.toml,
/// desalojo LRU por bytes (clave + punto afín estimado), así una
/// lluvia de pubkeys distintas no la infla sin límite (solo se
/// guardan las que sí están en la curva).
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
    final puntoR = multiplicarYSumar(s, generador, (n - e) % n, puntoPub);
    if (puntoR == null) return false;
    return puntoR.$2.isEven && puntoR.$1 == r;
  } catch (_) {
    return false;
  }
}
