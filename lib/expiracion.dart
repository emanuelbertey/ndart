/// Expiración NIP-40: tag `["expiration", "<unix>"]`.
/// Solo parsea y decide; rechazar/purgar es del handler/almacén.
library;

import 'evento.dart';

class Expiracion {
  const Expiracion(this.timestamp, this.error);

  /// Unix en segundos; null si el evento no expira.
  final int? timestamp;

  /// Motivo si algún tag `expiration` está mal formado.
  final String? error;

  /// Con varios tags vale el más temprano (el más restrictivo).
  factory Expiracion.desdeEvento(Evento e) {
    if (!e.tieneTag('expiration')) return const Expiracion(null, null);
    int? menor;
    for (final t in e.tags) {
      if (t.isEmpty || t[0] != 'expiration') continue;
      final valor = t.length >= 2 ? int.tryParse(t[1]) : null;
      if (valor == null || valor < 0) {
        return const Expiracion(
            null, 'invalid: tag expiration mal formado (NIP-40)');
      }
      if (menor == null || valor < menor) menor = valor;
    }
    return Expiracion(menor, null);
  }

  /// Como rust-nostr: expira cuando `expiration < ahora`; en el
  /// segundo exacto todavía vive.
  bool expiradoEn(int ahoraSegundos) =>
      timestamp != null && timestamp! < ahoraSegundos;

  bool get expirado =>
      expiradoEn(DateTime.now().millisecondsSinceEpoch ~/ 1000);
}
