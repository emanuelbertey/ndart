/// NIP-30, parte relay: emoji custom con tag `emoji`.
///
/// Forma de la spec: `["emoji", &lt;shortcode>, &lt;image-url>,
/// &lt;emoji-set-address>?]`, donde el shortcode MUST ser solo
/// alfanuméricos, guiones y guiones bajos, y la dirección
/// opcional apunta al set kind 30030 (NIP-51) del que sale,
/// como `30030:<pubkey hex64>:<d>`. La spec lo nombra para
/// kind 0/1/1111/7/30315, pero el mismo tag es el ítem de las
/// listas 10030/30030 y los clientes lo usan también en otros
/// kinds (chat, artículos): acá se valida la forma donde
/// aparezca, sin rechazar un kind por traerlo. La URL tiene
/// que ser http(s) con host, como ya exigían reaccion.dart
/// (NIP-25) y estado.dart (NIP-38), y un shortcode repetido
/// se rechaza: dos imágenes para el mismo `:shortcode:` es
/// ambiguo para el cliente que emojifica.
///
/// Un `:shortcode:` en el contenido sin su tag no se rechaza:
/// es texto común (la spec manda emojificar solo con tag);
/// la excepción kind 7 con contenido `:shortcode:` ya la
/// cubre reaccion.dart. El relay guarda/difunde como
/// cualquier evento; `emoji` no es tag de una letra, así que
/// no es filtrable por `#emoji` (NIP-01/12).
///
/// NIP-30, relay side: custom emoji with the `emoji` tag.
///
/// The spec shape is `["emoji", &lt;shortcode&gt;,
/// &lt;image-url&gt;, &lt;emoji-set-address&gt;?]`, where the
/// shortcode MUST contain only alphanumerics, hyphens and
/// underscores, and the optional address points at the kind
/// 30030 set (NIP-51) it came from, as
/// `30030:&lt;pubkey hex64&gt;:&lt;d&gt;`. The spec names it
/// for kinds 0/1/1111/7/30315, but the same tag is the item
/// of the 10030/30030 lists and clients use it in other
/// kinds too (chat, articles): here the shape is validated
/// wherever it appears, without rejecting a kind for
/// carrying it. The URL must be http(s) with a host, as
/// reaccion.dart (NIP-25) and estado.dart (NIP-38) already
/// required, and a repeated shortcode is rejected: two
/// images for the same `:shortcode:` would be ambiguous for
/// the client doing the emojifying.
///
/// A `:shortcode:` in the content without its tag is not
/// rejected: it is plain text (the spec says to emojify
/// only with the tag); the kind 7 exception, content being
/// a `:shortcode:`, is already covered by reaccion.dart.
/// The relay stores and broadcasts it like any other event;
/// `emoji` is not a single-letter tag, so it cannot be
/// filtered by `#emoji` (NIP-01/12).
library;

import 'evento.dart';

final _shortcode = RegExp(r'^[A-Za-z0-9_-]+$');
final _setEmoji = RegExp(r'^30030:[0-9a-f]{64}:', dotAll: true);

bool _urlImagenValida(String valor) {
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// null si el evento está bien formado según NIP-30.
///
/// Returns `null` when the event is well formed under
/// NIP-30, or a human-readable rejection reason starting
/// with `invalid:` when an `emoji` tag is malformed: wrong
/// arity, a shortcode with characters outside
/// alphanumerics, `-` and `_`, an image URL that is not
/// http(s) with a host, a set address that is not
/// `30030:&lt;pubkey hex64&gt;:&lt;d&gt;`, or a shortcode
/// repeated within the same event. Events without any
/// `emoji` tag always pass.
String? motivoEmojiInvalido(Evento evento) {
  if (!evento.tieneTag('emoji')) return null;
  final vistos = <String>{};
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'emoji') continue;
    if (t.length < 3 || t.length > 4 || !_shortcode.hasMatch(t[1])) {
      return 'invalid: tag emoji debe ser ["emoji", <shortcode '
          'alfanumérico/-/_>, <url imagen>, <set 30030>?] '
          '(NIP-30)';
    }
    if (!_urlImagenValida(t[2])) {
      return 'invalid: tag emoji con URL de imagen no http(s) '
          'con host (NIP-30)';
    }
    if (t.length == 4 && !_setEmoji.hasMatch(t[3])) {
      return 'invalid: tag emoji con set que no es '
          '30030:<pubkey hex64>:<d> (NIP-30)';
    }
    if (!vistos.add(t[1])) {
      return 'invalid: shortcode emoji repetido ":${t[1]}:" '
          '(NIP-30)';
    }
  }
  return null;
}
