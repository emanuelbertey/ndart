/// Expiración NIP-40: tag `["expiration", "<unix>"]`.
/// Solo parsea y decide; rechazar/purgar es del handler/almacén.
///
/// NIP-40 expiration: the `expiration` tag carries a Unix
/// timestamp in seconds after which the event stops being
/// valid. This file only parses the tag and decides whether
/// the event has expired; rejecting it on publish and purging
/// it from storage are the handler's and the store's jobs.
library;

import 'evento.dart';

/// The parsed NIP-40 expiration of an event: either a
/// [timestamp], an [error] for a malformed tag, or neither
/// when the event never expires.
class Expiracion {
  /// Creates an expiration result directly; normally built
  /// with [Expiracion.desdeEvento] from a received event.
  const Expiracion(this.timestamp, this.error);

  /// Unix en segundos; null si el evento no expira.
  ///
  /// Expiration time in Unix seconds; null when the event
  /// does not expire (or when [error] is set).
  final int? timestamp;

  /// Motivo si algún tag `expiration` está mal formado.
  ///
  /// Why an `expiration` tag is malformed (missing, not a
  /// number, or negative); null when every tag parsed fine.
  /// The relay rejects such events instead of storing them.
  final String? error;

  /// Con varios tags vale el más temprano (el más restrictivo).
  ///
  /// Parses the `expiration` tags of [e]. With several tags
  /// the earliest one wins, being the most restrictive; a
  /// single malformed tag makes the whole result an [error].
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
  ///
  /// Whether the event has expired at [ahoraSegundos] (Unix
  /// seconds). Like rust-nostr, it expires once the timestamp
  /// is strictly before now: at the exact expiration second
  /// the event is still alive.
  bool expiradoEn(int ahoraSegundos) =>
      timestamp != null && timestamp! < ahoraSegundos;

  /// Whether the event has already expired at the current
  /// time; see [expiradoEn] for the exact-second rule.
  bool get expirado =>
      expiradoEn(DateTime.now().millisecondsSinceEpoch ~/ 1000);
}
