/// NIP-7D, parte relay: hilos de foro kind 11. Un hilo es
/// la raíz de una conversación tipo foro: el texto va en
/// `content` y debería llevar un tag `title` con el título
/// (la spec dice SHOULD, no MUST: sin título entra igual,
/// el cliente muestra el content). Las respuestas no son
/// kind 11 ni notas kind 1 con `e`: son comentarios
/// NIP-22 kind 1111 con raíz `E`/`K=11`/`P` y padre
/// `e`/`k`/`p`, siempre contra la raíz para no anidar
/// jerarquías arbitrarias; eso ya lo valida
/// comentario.dart y el hilo se pide por `#E`.
///
/// Acá se valida la forma del hilo: content no vacío y,
/// si viene `title`, uno solo, exactamente
/// `["title", <string>]`, no vacío y de una sola línea
/// (dos títulos o uno con saltos serían ambiguos para la
/// lista de hilos). El `title` de otros kinds tiene otros
/// dueños (artículo NIP-23, clasificado NIP-99, etc.) y no
/// se toca acá. Tags desconocidos y los comunes (`t`
/// hashtag, `p` mención, `h` de grupo) pasan: los validan
/// sus propios NIP donde corresponda. Como `title` no es
/// tag de una letra, no se filtra por `#title`
/// (NIP-01/12); se lista por `kinds: [11]`.
///
/// NIP-7D, relay side: forum threads, kind 11. A thread is
/// the root of a forum-style conversation: the text goes in
/// `content` and it should carry a `title` tag with the
/// title (the spec says SHOULD, not MUST: without a title it
/// still gets in, and the client shows the content). Replies
/// are neither kind 11 nor kind 1 notes with `e`: they are
/// NIP-22 comments, kind 1111, with root `E`/`K=11`/`P` and
/// parent `e`/`k`/`p`, always against the root so arbitrary
/// hierarchies do not nest; comentario.dart already
/// validates that, and the thread is requested by `#E`.
///
/// What is validated here is the thread's shape: non-empty
/// content and, when a `title` is present, exactly one,
/// exactly `["title", "the title"]`, non-empty and a single
/// line (two titles, or one with line breaks, would be
/// ambiguous for the thread list). The `title` of other
/// kinds belongs to their owners (NIP-23 article, NIP-99
/// classified, and so on) and is not touched here. Unknown
/// tags and the common ones (`t` hashtag, `p` mention, `h`
/// group) pass: their own NIPs validate them where that
/// applies. Since `title` is not a single-letter tag, it is
/// not filtered by `#title` (NIP-01/12); threads are listed
/// by `kinds: [11]`.
library;

import 'evento.dart';

String _invalido(String detalle) => 'invalid: $detalle (NIP-7D)';

/// null si no es kind 11 o si está bien formado.
///
/// Why [evento] is not a well-formed kind 11 forum thread,
/// or null when it is not kind 11 at all or when it is well
/// formed: non-empty `content`, and at most one `title` tag
/// of exactly two elements, non-empty and a single line
/// with no control characters. The returned reason is ready
/// to send back in an `OK`/`CLOSED` message.
String? motivoForoInvalido(Evento evento) {
  if (evento.kind != 11) return null;

  if (evento.content.trim().isEmpty) {
    return _invalido('hilo kind 11 sin texto en content');
  }

  var vistos = 0;
  for (final tag in evento.tags) {
    if (tag.isEmpty || tag[0] != 'title') continue;
    vistos++;
    if (vistos > 1) {
      return _invalido('tag title duplicado en hilo kind 11');
    }
    if (tag.length != 2) {
      return _invalido('tag title debe ser '
          '["title", <string>]');
    }
    final titulo = tag[1];
    if (titulo.trim().isEmpty) {
      return _invalido('título vacío, omití el tag title');
    }
    for (final c in titulo.codeUnits) {
      if (c < 0x20 || c == 0x7f) {
        return _invalido('título de una sola línea, sin '
            'saltos ni controles');
      }
    }
  }
  return null;
}
