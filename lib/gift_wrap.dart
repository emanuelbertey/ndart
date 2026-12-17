/// NIP-59, parte relay: gift wrap.
///
/// Capas: rumor (sin firmar, adentro) -> sello kind 13 (firmado
/// por el autor real, tags SIEMPRE vacíos, content NIP-44) ->
/// gift wrap kind 1059 (clave descartable, tag `p` al
/// destinatario, content NIP-44 del sello) o su variante
/// efímera kind 21059 (misma forma, el relay NO lo guarda:
/// semántica efímera 20000-29999 de NIP-01).
///
/// Lo que hace el relay acá:
/// - valida la forma: content con forma de payload NIP-44 v2
///   (sin descifrar: no tiene las claves), al menos un `p`
///   destinatario hex64 sin repetir con relay hint ws/wss
///   opcional; otros tags de ruteo (nonce PoW NIP-13,
///   expiration NIP-40) pasan.
/// - el sello 13 no se publica suelto: es capa interna y
///   difundirlo revelaría al autor real; solo viaja adentro
///   del wrap (como el token 27235 de NIP-98, no va por WS).
/// - sirve 1059 solo a su destinatario autenticado (NIP-42) en
///   REQ/COUNT/negentropy/difusión (portón SQL en
///   almacen_sqlite + evento_handler), y el 21059 efímero solo
///   en vivo a su destinatario autenticado: pedirlo sin auth
///   es auth-required y nunca queda guardado.
/// - borrado: el destinatario puede borrar con kind 5 (NIP-09)
///   el wrap que le p-taguea aunque lo firmó la clave
///   descartable, y la tumba impide que resucite (la spec lo
///   pide SHOULD; el vanish NIP-62 ya hacía lo mismo).
///
/// NIP-59, relay side: gift wrap.
///
/// Layers: rumor (unsigned, inside) -> seal kind 13 (signed by
/// the real author, tags ALWAYS empty, NIP-44 content) ->
/// gift wrap kind 1059 (throwaway key, `p` tag to the
/// recipient, NIP-44 content holding the seal), or its
/// ephemeral variant kind 21059 (same shape; the relay does
/// NOT store it: NIP-01 ephemeral semantics, 20000-29999).
///
/// What the relay does here:
/// - validates the shape: content shaped like a NIP-44 v2
///   payload (without decrypting: it has no keys), at least
///   one `p` recipient as hex64, no repeats, optional ws/wss
///   relay hint; other routing tags (NIP-13 PoW nonce,
///   NIP-40 expiration) pass through.
/// - the seal 13 is never published on its own: it is an inner
///   layer and broadcasting it would reveal the real author;
///   it only travels inside the wrap (like the NIP-98 token
///   27235, it does not go over WS).
/// - serves 1059 only to its NIP-42 authenticated recipient in
///   REQ/COUNT/negentropy/broadcast (SQL gate in
///   almacen_sqlite + evento_handler), and the ephemeral 21059
///   only live to its authenticated recipient: asking for it
///   without auth is auth-required and it is never stored.
/// - deletion: the recipient can delete, with kind 5 (NIP-09),
///   the wrap `p`-tagging them even though the throwaway key
///   signed it, and the tombstone keeps it from coming back
///   (the spec asks this as SHOULD; the NIP-62 vanish already
///   did the same).
library;

import 'evento.dart';
import 'nip44.dart';

/// Kinds gift wrap que el relay rutea a un destinatario.
///
/// Gift wrap kinds the relay routes to a recipient.
const kindsGiftWrap = {1059, 21059};

/// Whether [kind] is a gift wrap kind (1059 or 21059).
bool isGiftWrap(int kind) => kindsGiftWrap.contains(kind);

/// ¿El filtro pide explícitamente gift wrap? (sin kinds no
/// cuenta: un REQ amplio no se rechaza, el portón oculta).
///
/// Whether the filter explicitly asks for gift wrap (no kinds
/// does not count: a broad REQ is not rejected, the gate
/// hides them instead).
bool requestsGiftWrap(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isGiftWrap);

/// Destinatarios `p` de un wrap (ya validados al entrar).
///
/// `p` recipients of a wrap (already validated on entry).
List<String> giftWrapRecipients(Evento evento) => [
      for (final t in evento.tags)
        if (t.length >= 2 && t[0] == 'p') t[1],
    ];

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// null si no es sello/wrap o si está bien formado; motivo si no.
///
/// Null if the event is neither seal nor wrap, or if it is
/// well formed; otherwise the rejection reason. For a seal
/// (kind 13) the tags must be empty and the content a valid
/// NIP-44 v2 payload. For a wrap (1059/21059) the content
/// must be a valid NIP-44 v2 payload and there must be at
/// least one `p` tag holding a hex64 recipient pubkey, with
/// no repeated recipient and, when present, a ws/wss relay
/// hint. The relay never decrypts: it has no keys for this.
String? invalidGiftWrapReason(Evento evento) {
  String invalido(String detalle) => 'invalid: $detalle (NIP-59)';
  if (evento.kind == 13) {
    if (evento.tags.isNotEmpty) {
      return invalido('sello kind 13 con tags: deben ir vacíos');
    }
    if (!esPayloadNip44Valido(evento.content)) {
      return invalido('sello kind 13 sin payload NIP-44 v2 válido');
    }
    return null;
  }
  if (!isGiftWrap(evento.kind)) return null;
  if (!esPayloadNip44Valido(evento.content)) {
    return invalido(
        'gift wrap kind ${evento.kind} sin payload NIP-44 v2 válido');
  }
  final destinatarios = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || tag[0] != 'p') continue;
    if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
      return invalido('tag p de gift wrap debe ser pubkey hex64 '
          'con relay hint opcional');
    }
    if (!destinatarios.add(tag[1])) {
      return invalido('destinatario p repetido en gift wrap');
    }
    if (tag.length == 3 && !_urlRelayValida(tag[2])) {
      return invalido('relay hint de p en gift wrap no es ws(s)');
    }
  }
  if (destinatarios.isEmpty) {
    return invalido('gift wrap kind ${evento.kind} sin tag p '
        'al destinatario');
  }
  return null;
}
