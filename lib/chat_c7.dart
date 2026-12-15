/// NIP-C7 Chats, parte relay: mensaje kind 9, respuesta con tag
/// `q` = ["q", <event-id>, <relay-url>, <pubkey>] citando al padre.
/// El relay guarda/difunde como evento regular y filtra por `#q`
/// (respuestas) y `#h` (canal/grupo, convención NIP-29) vía el
/// índice de tags de una letra. Acá solo se valida la forma C7.
///
/// NIP-C7 Chats, relay side: a kind 9 chat message, and a reply
/// quoting its parent with a `q` tag shaped
/// `["q", <event-id>, <relay-url>, <pubkey>]`. The relay stores
/// and broadcasts it as a regular event and filters by `#q`
/// (replies) and `#h` (channel/group, the NIP-29 convention)
/// through the single-letter tag index. This file only
/// validates the C7 shape; storage and broadcast live elsewhere.
library;

import 'evento.dart';

/// Kind del mensaje de chat NIP-C7.
///
/// The NIP-C7 chat message kind.
const kindChatC7 = 9;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// null si no es kind 9 o si es un chat C7 bien formado;
/// motivo de rechazo si no.
///
/// Returns null when [evento] is not kind 9 (nothing to check
/// here) or when it is a well-formed C7 chat message; otherwise
/// returns the rejection reason. A well-formed message has
/// non-blank content, every `q` tag is
/// `["q", <event-id hex64>, <relay-url>, <pubkey>]` (the relay
/// URL and pubkey parts optional, the pubkey hex64 when given),
/// and every `h` channel/group tag carries a non-empty value.
String? motivoChatC7Invalido(Evento evento) {
  if (evento.kind != kindChatC7) return null;
  if (evento.content.trim().isEmpty) {
    return 'invalid: chat C7 sin contenido';
  }
  for (final tag in evento.tags) {
    if (tag.isEmpty) continue;
    if (tag[0] == 'q') {
      if (tag.length < 2 || tag.length > 4 || !_hex64.hasMatch(tag[1])) {
        return 'invalid: tag q C7 debe ser '
            '["q", <event-id hex64>, <relay-url>, <pubkey>]';
      }
      if (tag.length == 4 && tag[3].isNotEmpty && !_hex64.hasMatch(tag[3])) {
        return 'invalid: pubkey del tag q C7 no es hex64';
      }
    }
    if (tag[0] == 'h' && (tag.length < 2 || tag[1].isEmpty)) {
      return 'invalid: tag h de canal/grupo vacío';
    }
  }
  return null;
}
