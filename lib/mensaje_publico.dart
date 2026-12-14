/// NIP-A4, parte relay: mensajes públicos kind 24. Texto
/// plano en `content` para uno o más destinatarios en
/// tags `p` (con relay hint ws(s) opcional). No hay hilos:
/// los tags `e` están prohibidos por la spec, porque un
/// kind 24 no responde a otro evento; citar va con tag
/// `q` (NIP-18, validado en repost.dart donde aparezca) y
/// la expiración con NIP-40, que la spec recomienda. Es
/// público de verdad: cualquiera lo lee, sin expectativa
/// de privacidad, y no se confunde con el rumor kind 14
/// de los DM NIP-17 (este va firmado y a la vista).
///
/// A qué relays mandarlo (inbox del destinatario, outbox
/// del autor) es ruteo del cliente: eso es NIP-65, que
/// acá no se implementa por orden expresa de Emanuel; el
/// relay solo valida la forma, guarda y difunde, y sirve
/// por `#p` para la pantalla de notificaciones. Tags
/// desconocidos pasan.
library;

import 'evento.dart';
import 'hex.dart';

String _invalido(String detalle) => 'invalid: $detalle (NIP-A4)';

bool _esRelayHint(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// null si no es kind 24 o si está bien formado.
String? motivoMensajePublicoInvalido(Evento evento) {
  if (evento.kind != 24) return null;

  if (evento.content.trim().isEmpty) {
    return _invalido('mensaje kind 24 sin texto en content');
  }

  final destinatarios = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty) continue;
    // Sin hilos: un e convertiría el aviso suelto en
    // respuesta, que es justo lo que la spec prohíbe.
    if (tag[0] == 'e') {
      return _invalido('kind 24 no lleva tag e: no hay '
          'hilos ni respuestas, citar va con q');
    }
    if (tag[0] != 'p') continue;
    if (tag.length < 2 || tag.length > 3) {
      return _invalido('tag p debe ser ["p", <pubkey>, '
          '<relay hint?>]');
    }
    if (!esHexMinuscula(tag[1], 64)) {
      return _invalido('destinatario p debe ser pubkey '
          'hex64 en minúscula');
    }
    if (!destinatarios.add(tag[1])) {
      return _invalido('destinatario p repetido');
    }
    if (tag.length == 3 && !_esRelayHint(tag[2])) {
      return _invalido('relay hint de p no es una URL '
          'ws(s) válida');
    }
  }
  if (destinatarios.isEmpty) {
    return _invalido('mensaje kind 24 sin destinatarios: '
        'exige al menos un tag p');
  }
  return null;
}
