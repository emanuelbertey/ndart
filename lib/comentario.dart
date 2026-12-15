/// NIP-22 Comentarios, parte relay: kind 1111 es una nota enhebrada
/// siempre acotada a una raíz. La raíz va en mayúsculas (`E` evento,
/// `A` coordenada direccionable o `I` identificador externo NIP-73,
/// con `K` = kind/tipo de la raíz y `P` = su autor si lo hay) y el
/// padre directo en minúsculas (`e`/`a`/`i`, con `k` y `p`). En un
/// comentario de primer nivel raíz y padre son el mismo objeto; en
/// una respuesta el padre es otro comentario (`k` = 1111) y la raíz
/// sigue siendo el objeto comentado. Así un cliente pide todo el
/// hilo por `#A`/`#E`/`#I` y las respuestas directas por `#e`.
///
/// El relay valida la forma: contenido no vacío, exactamente un
/// ámbito raíz y uno padre, `K`/`k` presentes y coherentes con el
/// ámbito (kind numérico para evento/coordenada, tipo externo para
/// `I`/`i`, y en coordenada el kind y el autor de la coordenada),
/// `P`/`p` hex64 cuando el ámbito es un evento Nostr, y nunca
/// comentar una nota kind 1 (la spec lo prohíbe: para eso NIP-10).
/// Lo válido se guarda/difunde y se filtra por los tags de una
/// letra, mayúsculas incluidas (`#A`, `#E`, `#I`, `#K`, `#P`).
///
/// NIP-22 comments, relay side: kind 1111 is a threaded note
/// always scoped to a root. The root goes in uppercase (`E` for
/// an event, `A` for an addressable coordinate or `I` for an
/// external NIP-73 identifier, with `K` = the root's kind/type
/// and `P` = its author when there is one) and the direct parent
/// in lowercase (`e`/`a`/`i`, with `k` and `p`). In a top-level
/// comment root and parent are the same object; in a reply the
/// parent is another comment (`k` = 1111) and the root stays the
/// commented object. That way a client asks for the whole thread
/// by `#A`/`#E`/`#I` and for direct replies by `#e`.
///
/// The relay validates the shape: non-empty content, exactly one
/// root scope and one parent scope, `K`/`k` present and
/// consistent with the scope (numeric kind for event/coordinate,
/// external type for `I`/`i`, and for a coordinate the kind and
/// author taken from the coordinate itself), `P`/`p` hex64 when
/// the scope is a Nostr event, and never commenting on a kind 1
/// note (the spec forbids it: that is what NIP-10 is for). Valid
/// comments are stored/broadcast and filtered by the single-letter
/// tags, uppercase included (`#A`, `#E`, `#I`, `#K`, `#P`).
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _kindNumerico = RegExp(r'^(0|[1-9]\d*)$');
final _tipoExterno = RegExp(r'^[A-Za-z0-9][A-Za-z0-9:._/-]*$');

/// Un ámbito (raíz o padre) ya validado, para cruzar raíz/padre.
/// A validated scope (root or parent), used to cross-check both.
class _Ambito {
  _Ambito(this.letra, this.valor, this.kind);
  final String letra; // E/A/I o e/a/i, tal como vino (as it arrived)
  final String valor;
  final String kind; // valor de K o k (the K or k value)

  /// Mismo objeto que otro ámbito, sin importar mayúsculas.
  /// Same object as another scope, ignoring letter case.
  bool mismoObjeto(_Ambito otro) =>
      letra.toLowerCase() == otro.letra.toLowerCase() &&
      valor == otro.valor &&
      kind == otro.kind;
}

/// Valida un nivel (raíz si [raiz], padre si no). Devuelve el ámbito
/// o deja el motivo en [motivo] vía record.
///
/// Validates one level (root when [raiz], parent otherwise).
/// Returns the scope, or the rejection reason in the record.
({_Ambito? ambito, String? motivo}) _nivel(Evento evento,
    {required bool raiz}) {
  final letras = raiz ? const ['E', 'A', 'I'] : const ['e', 'a', 'i'];
  final letraKind = raiz ? 'K' : 'k';
  final letraAutor = raiz ? 'P' : 'p';
  final nombre = raiz ? 'raíz' : 'padre';
  final delNombre = raiz ? 'de la raíz' : 'del padre';
  List<List<String>> tags(String n) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == n) t
      ];

  final ambitos = [for (final l in letras) ...tags(l)];
  if (ambitos.length != 1) {
    return (
      ambito: null,
      motivo: 'invalid: comentario kind 1111 debe tener exactamente '
          'un ámbito $nombre (${letras.join('/')}), tiene '
          '${ambitos.length} (NIP-22)'
    );
  }
  final ambito = ambitos.single;
  final letra = ambito[0];
  if (ambito.length < 2 || ambito[1].isEmpty) {
    return (
      ambito: null,
      motivo: 'invalid: tag $letra de comentario sin valor (NIP-22)'
    );
  }
  final valor = ambito[1];

  final kinds = tags(letraKind);
  if (kinds.length != 1 || kinds.single.length < 2) {
    return (
      ambito: null,
      motivo: 'invalid: comentario kind 1111 debe tener exactamente '
          'un tag $letraKind con el kind/tipo $delNombre (NIP-22)'
    );
  }
  final kind = kinds.single[1];

  final autores = tags(letraAutor);
  for (final t in autores) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraAutor de comentario no es '
            'pubkey hex64 (NIP-22)'
      );
    }
  }
  final pubs = [for (final t in autores) t[1]];

  if (letra.toLowerCase() == 'i') {
    // Ámbito externo (NIP-73): K/k es el tipo (web, podcast:guid…),
    // no un kind numérico; no hay autor Nostr que apuntar.
    // External scope (NIP-73): K/k is the type (web,
    // podcast:guid...), not a numeric kind; there is no Nostr
    // author to point at.
    if (_kindNumerico.hasMatch(kind) || !_tipoExterno.hasMatch(kind)) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraKind de comentario externo debe '
            'ser el tipo NIP-73 (p. ej. web), no "$kind" (NIP-22)'
      );
    }
    return (ambito: _Ambito(letra, valor, kind), motivo: null);
  }

  // Ámbito Nostr (evento o coordenada): K/k numérico, nunca kind 1.
  // Nostr scope (event or coordinate): numeric K/k, never kind 1.
  if (!_kindNumerico.hasMatch(kind) || int.parse(kind) > 65535) {
    return (
      ambito: null,
      motivo: 'invalid: tag $letraKind de comentario no es kind '
          'numérico (NIP-22)'
    );
  }
  if (kind == '1') {
    return (
      ambito: null,
      motivo: 'invalid: comentario kind 1111 no puede responder a '
          'una nota kind 1, para eso NIP-10 (NIP-22)'
    );
  }
  if (pubs.isEmpty) {
    return (
      ambito: null,
      motivo: 'invalid: comentario kind 1111 sin tag $letraAutor '
          'con el autor $delNombre (NIP-22)'
    );
  }

  if (letra.toLowerCase() == 'e') {
    if (!_hex64.hasMatch(valor)) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letra de comentario no es id '
            'hex64 (NIP-22)'
      );
    }
    // Pubkey hint (4.º elemento): si viene, es el autor y tiene que
    // estar entre los P/p declarados.
    // Pubkey hint (4th element): when present it is the author
    // and must be among the declared P/p tags.
    if (ambito.length >= 4 && ambito[3].isNotEmpty) {
      if (!_hex64.hasMatch(ambito[3])) {
        return (
          ambito: null,
          motivo: 'invalid: pubkey hint del tag $letra no es '
              'hex64 (NIP-22)'
        );
      }
      if (!pubs.contains(ambito[3])) {
        return (
          ambito: null,
          motivo: 'invalid: pubkey hint del tag $letra no coincide '
              'con ningún tag $letraAutor (NIP-22)'
        );
      }
    }
  } else {
    final coord = _coordenada.firstMatch(valor);
    if (coord == null) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letra de comentario no es coordenada '
            'kind:pubkey:d (NIP-22)'
      );
    }
    if (coord.group(1) != kind) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraKind "$kind" no coincide con '
            'el kind de la coordenada $letra (NIP-22)'
      );
    }
    if (!pubs.contains(coord.group(2))) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraAutor no es el autor de la '
            'coordenada $letra (NIP-22)'
      );
    }
  }
  return (ambito: _Ambito(letra, valor, kind), motivo: null);
}

/// null si no es comentario o si está bien formado; motivo si no.
///
/// Returns null when [evento] is not a kind 1111 comment or is a
/// well-formed one; otherwise returns the rejection reason. A
/// valid comment has non-empty content, exactly one root scope
/// (`E`/`A`/`I` with `K`, plus `P` for Nostr scopes) and one
/// parent scope (`e`/`a`/`i` with `k`, plus `p`); the parent is
/// either the root itself (top level) or another comment
/// (`k` = 1111), and the root is never a kind 1 note.
String? motivoComentarioInvalido(Evento evento) {
  if (evento.kind != 1111) return null;
  if (evento.content.trim().isEmpty) {
    return 'invalid: comentario kind 1111 sin contenido (NIP-22)';
  }
  final raiz = _nivel(evento, raiz: true);
  if (raiz.motivo != null) return raiz.motivo;
  final padre = _nivel(evento, raiz: false);
  if (padre.motivo != null) return padre.motivo;

  // Coherencia raíz/padre: o es primer nivel (padre = raíz) o el
  // padre es otro comentario. Un padre distinto que no sea 1111
  // dejaría el hilo colgando de dos objetos a la vez.
  // Root/parent consistency: either top level (parent = root)
  // or the parent is another comment. A different parent that is
  // not kind 1111 would hang the thread off two objects at once.
  if (!raiz.ambito!.mismoObjeto(padre.ambito!) &&
      padre.ambito!.kind != '1111') {
    return 'invalid: comentario kind 1111 con padre distinto de la '
        'raíz que no es otro comentario k=1111 (NIP-22)';
  }
  return null;
}
