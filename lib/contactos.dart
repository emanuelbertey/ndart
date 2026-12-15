/// NIP-02 Lista de seguidos, parte relay: kind 3 reemplazable
/// (queda solo la última por autor, NIP-01) con un tag
/// `["p", &lt;pubkey hex64>, &lt;relay hint ws/wss opcional>, &lt;petname
/// opcional>]` por seguido, sin pubkeys repetidas. El `content`
/// histórico es vacío o un objeto JSON relay -> {"read": bool,
/// "write": bool}; otra cosa no es una lista de contactos.
/// Tags ajenos a NIP-02 (p. ej. `-` NIP-70, `expiration` NIP-40)
/// no se rechazan acá: los valida su propio módulo. El relay
/// guarda/difunde/filtra por `#p`, así un cliente arma su feed
/// con REQ authors de la lista.
///
/// NIP-02 follow list, relay side: kind 3 is replaceable
/// (only the latest per author is kept, NIP-01) with one
/// `["p", &lt;pubkey hex64>, &lt;optional ws/wss relay hint>,
/// &lt;optional petname>]` tag per followed account and no
/// repeated pubkeys. The legacy `content` is empty or a JSON
/// object mapping relay URLs to `{"read": bool, "write":
/// bool}`; anything else is not a contact list. Tags that
/// belong to other NIPs (for example `-` from NIP-70 or
/// `expiration` from NIP-40) are not rejected here: their own
/// modules validate them. The relay stores, broadcasts and
/// filters by `#p`, so a client builds its feed with a REQ
/// whose authors come from the list.
library;


import 'evento.dart';
import 'limites.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

bool _esUrlRelay(String texto) {
  final uri = Uri.tryParse(texto);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// null si no es kind 3 o si está bien formado; motivo si no.
///
/// Returns null when [evento] is not kind 3 or is well
/// formed; otherwise a rejection reason. A kind 3 event is
/// rejected when a `p` tag does not carry a 64-character
/// lowercase hex pubkey, when a pubkey is repeated, when a
/// relay hint is present but is not a ws/wss URL, or when
/// `content` is neither empty nor a JSON object mapping
/// ws/wss relay URLs to objects whose only fields are the
/// booleans `read` and `write`.
String? motivoContactosInvalido(Evento evento) {
  if (evento.kind != 3) return null;
  final vistos = <String>{};
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'p') continue;
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag p de lista de seguidos no es pubkey '
          'hex64 (NIP-02)';
    }
    if (!vistos.add(t[1])) {
      return 'invalid: pubkey repetida en lista de seguidos (NIP-02)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_esUrlRelay(t[2])) {
      return 'invalid: relay hint de tag p no es URL ws/wss (NIP-02)';
    }
  }
  final contenido = evento.content.trim();
  if (contenido.isEmpty) return null;
  Object? decodificado;
  try {
    decodificado = jsonDecodeAcotado(contenido);
  } on FormatException {
    return 'invalid: content de kind 3 no es vacío ni JSON de '
        'relays (NIP-02)';
  }
  if (decodificado is! Map) {
    return 'invalid: content de kind 3 no es objeto JSON de '
        'relays (NIP-02)';
  }
  for (final entrada in decodificado.entries) {
    final clave = entrada.key;
    final valor = entrada.value;
    if (clave is! String || !_esUrlRelay(clave) || valor is! Map) {
      return 'invalid: content de kind 3 con relay o valor '
          'inválido (NIP-02)';
    }
    for (final campo in valor.entries) {
      if ((campo.key != 'read' && campo.key != 'write') ||
          campo.value is! bool) {
        return 'invalid: content de kind 3 solo admite '
            'read/write booleanos por relay (NIP-02)';
      }
    }
  }
  return null;
}
