/// NIP-C7 Chats, parte relay: mensaje kind 9, respuesta con tag
/// `q` = ["q", <event-id>, <relay-url>, <pubkey>] citando al padre.
/// El relay guarda/difunde como evento regular y filtra por `#q`
/// (respuestas) y `#h` (canal/grupo, convención NIP-29) vía el
/// índice de tags de una letra. Acá solo se valida la forma C7.
library;

import 'evento.dart';

const kindChatC7 = 9;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// null si no es kind 9 o si es un chat C7 bien formado;
/// motivo de rechazo si no.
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
