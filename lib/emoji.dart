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
