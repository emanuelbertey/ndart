/// Pedido de borrado NIP-09: evento kind 5 con tags `e` (ids) y
/// `a` (coordenadas kind:pubkey:d de reemplazables/direccionables).
/// Solo parsea; aplicar el borrado es del almacén.
///
/// NIP-09 deletion request: a kind 5 event with `e` tags
/// (event ids) and `a` tags (kind:pubkey:d coordinates of
/// replaceable/addressable events). This library only
/// parses; applying the deletion is the store's job.
library;

import 'evento.dart';
import 'hex.dart';

/// Coordenada `kind:pubkey:d` de un tag `a`.
///
/// The `kind:pubkey:d` coordinate from an `a` tag.
class Coordenada {
  /// Crea la coordenada con sus tres partes ya parseadas.
  ///
  /// Creates the coordinate from its three parsed parts.
  const Coordenada(this.kind, this.pubkey, this.d);

  /// Kind del evento apuntado.
  ///
  /// Kind of the targeted event.
  final int kind;

  /// Pubkey del autor del evento apuntado, en hex.
  ///
  /// Pubkey of the targeted event's author, in hex.
  final String pubkey;

  /// Valor del tag `d` (puede ser vacío y contener `:`).
  ///
  /// The `d` tag value (may be empty and may contain `:`).
  final String d;

  /// Si el kind es reemplazable: 0, 3 o 10000 a 19999.
  ///
  /// Whether the kind is replaceable: 0, 3, or 10000 to
  /// 19999.
  bool get esReemplazable =>
      kind == 0 || kind == 3 || (kind >= 10000 && kind < 20000);

  /// Si el kind es direccionable: 30000 a 39999.
  ///
  /// Whether the kind is addressable: 30000 to 39999.
  bool get esDireccionable => kind >= 30000 && kind < 40000;

  /// En reemplazables el `d` no identifica: se normaliza a vacío.
  ///
  /// For replaceable kinds the `d` does not identify the
  /// event, so it is normalized to empty; only addressable
  /// kinds keep it.
  String get dNormalizado => esDireccionable ? d : '';
}

/// Pedido de borrado ya parseado: ids y coordenadas a borrar.
///
/// A parsed deletion request: the ids and coordinates to
/// delete.
class Borrado {
  /// Crea el pedido con las listas ya parseadas.
  ///
  /// Creates the request from the already parsed lists.
  Borrado(this.ids, this.coordenadas);

  /// Ids de evento de los tags `e` bien formados.
  ///
  /// Event ids from the well-formed `e` tags.
  final List<String> ids;

  /// Coordenadas de los tags `a` bien formados, sin repetir.
  ///
  /// Coordinates from the well-formed `a` tags, with
  /// duplicates removed.
  final List<Coordenada> coordenadas;

  // Sin RegExp por tag (hex.dart, esHexMinuscula): el hasMatch
  // hex64 costaba ~5 µs por tag y un kind 5 puede traer 1.200
  // tags `a`/`e` en un mensaje — ~6 ms de hilo principal solo
  // en validar hex, en cada re-publicación duplicada.
  // No RegExp per tag (hex.dart, esHexMinuscula): the hex64
  // hasMatch cost about 5 µs per tag, and a kind 5 can carry
  // 1,200 `a`/`e` tags in one message -- about 6 ms of main
  // thread just validating hex, on every duplicate
  // re-publication.

  /// Tags mal formados se ignoran, como en rust-nostr.
  /// Coordenadas repetidas se deduplican (por kind/pubkey/`d`
  /// normalizado, orden de primera aparición): aplicar el
  /// borrado cobraba upsert de tumba + consulta de candidatos
  /// por copia, y un kind 5 con 1.200 copias de la misma
  /// coordenada tardaba 13,0 ms por OK en cada
  /// re-publicación duplicada —que saltea Schnorr pero
  /// re-aplica el borrado— y 5,2 ms deduplicada
  /// (banco/bench_borrado_coords.py). La semántica es de
  /// conjunto: la tumba y los candidatos de una copia son los
  /// de todas.
  ///
  /// Parses the deletion request from a kind 5 [e] event.
  /// Malformed tags are ignored, as in rust-nostr, and so
  /// is an `e` tag pointing at the kind 5 event itself.
  /// Repeated coordinates are deduplicated (by kind,
  /// pubkey, and normalized `d`, in first-appearance
  /// order): applying the deletion paid a tombstone upsert
  /// plus a candidate lookup per copy, and a kind 5 with
  /// 1,200 copies of the same coordinate took 13.0 ms per
  /// OK on every duplicate re-publication -- which skips
  /// Schnorr but re-applies the deletion -- versus 5.2 ms
  /// deduplicated (banco/bench_borrado_coords.py). The
  /// semantics are set-like: one copy's tombstone and
  /// candidates are every copy's.
  factory Borrado.desdeEvento(Evento e) {
    final ids = <String>[];
    final coordenadas = <Coordenada>[];
    final vistas = <(int, String, String)>{};
    for (final t in e.tags) {
      if (t.length < 2) continue;
      if (t[0] == 'e' && esHexMinuscula(t[1], 64) && t[1] != e.id) {
        ids.add(t[1]);
      } else if (t[0] == 'a') {
        final c = _coordenada(t[1]);
        if (c != null && vistas.add((c.kind, c.pubkey, c.dNormalizado))) {
          coordenadas.add(c);
        }
      }
    }
    return Borrado(ids, coordenadas);
  }

  static Coordenada? _coordenada(String valor) {
    final i1 = valor.indexOf(':');
    if (i1 <= 0) return null;
    final i2 = valor.indexOf(':', i1 + 1);
    if (i2 < 0) return null;
    final kind = int.tryParse(valor.substring(0, i1));
    final pubkey = valor.substring(i1 + 1, i2);
    if (kind == null || kind < 0 || kind > 65535) return null;
    if (!esHexMinuscula(pubkey, 64)) return null;
    // El d puede contener ':'; todo lo que sigue es suyo.
    // The d may contain ':'; everything after it is its.
    return Coordenada(kind, pubkey, valor.substring(i2 + 1));
  }
}
