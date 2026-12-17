/// NIP-46, parte relay: firma remota (bunker).
///
/// Cliente y firmante remoto se hablan con eventos efímeros
/// kind 24133: el cliente firma con su clave descartable,
/// cifra el pedido JSON-RPC (`connect`, `sign_event`, `ping`,
/// `get_public_key`, `nip44_encrypt`...) con NIP-44 a la
/// pubkey del firmante y lo p-taguea; el firmante responde
/// igual, p-tagueando al cliente. El relay es solo el caño:
/// no es firmante, no tiene claves de nadie y no descifra.
///
/// Lo que hace el relay acá:
/// - valida la forma: un solo tag `p` destinatario hex64
///   (distinto del autor, relay hint ws/wss opcional) y
///   `content` con forma de payload NIP-44 v2 (sin descifrar).
///   Otros tags que filtren metadatos (`e`, `t`...) no van:
///   solo pasan los de ruteo genéricos (`expiration` NIP-40,
///   `nonce` NIP-13, `-` NIP-70).
/// - no lo guarda: 24133 es efímero (20000-29999, NIP-01),
///   así que un REQ posterior no lo resucita ni COUNT lo ve.
/// - lo difunde en vivo solo a su destinatario autenticado
///   (NIP-42), igual que el gift wrap efímero 21059: pedir
///   24133 sin auth es auth-required y un suscripto amplio
///   sin autenticar no lo recibe. El contenido ya va cifrado,
///   pero quién le pide firmar a quién y cuándo es metadato
///   sensible que no se regala a cualquier suscripto.
///   Publicar no exige auth: el pedido va cifrado al
///   destinatario y exigirla no frena el spam (claves
///   descartables), solo rompe clientes.
///
/// NIP-46, relay side: remote signing (bunker).
///
/// Client and remote signer talk through ephemeral kind 24133
/// events: the client signs with its throwaway key, encrypts
/// the JSON-RPC request (`connect`, `sign_event`, `ping`,
/// `get_public_key`, `nip44_encrypt`, ...) with NIP-44 to the
/// signer's pubkey and p-tags it; the signer replies the same
/// way, p-tagging the client. The relay is only the pipe: it
/// is not a signer, holds nobody's keys and decrypts nothing.
///
/// What the relay does here:
/// - validates the shape: a single `p` tag with a hex64
///   recipient (different from the author, optional ws/wss
///   relay hint) and `content` shaped like a NIP-44 v2 payload
///   (without decrypting). Other tags that would leak metadata
///   (`e`, `t`, ...) are not allowed: only generic routing
///   tags pass (`expiration` NIP-40, `nonce` NIP-13, `-`
///   NIP-70).
/// - does not store it: 24133 is ephemeral (20000-29999,
///   NIP-01), so a later REQ does not resurrect it and COUNT
///   does not see it.
/// - broadcasts it live only to its authenticated recipient
///   (NIP-42), like the ephemeral gift wrap 21059: asking for
///   24133 without auth is auth-required and a broad
///   unauthenticated subscription does not receive it. The
///   content is already encrypted, but who asks whom to sign
///   and when is sensitive metadata that is not given away to
///   any subscriber. Publishing does not require auth: the
///   request is encrypted to the recipient and requiring it
///   does not stop spam (throwaway keys), it only breaks
///   clients.
library;

import 'evento.dart';
import 'hex.dart';
import 'nip44.dart';

/// Kind de pedido/respuesta de firma remota NIP-46.
/// NIP-46 remote-signing request/response kind.
const kindRemoteSigning = 24133;

/// Whether [kind] is the NIP-46 remote-signing kind (24133).
bool isRemoteSigning(int kind) => kind == kindRemoteSigning;

/// ¿El filtro pide explícitamente firma remota? (sin kinds no
/// cuenta: un REQ amplio no se rechaza, la difusión oculta).
///
/// Whether a filter explicitly asks for remote signing. With
/// no kinds it does not count: a broad REQ is not rejected,
/// broadcast simply hides these events from it.
bool requestsRemoteSigning(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isRemoteSigning);

/// Destinatario `p` de un 24133 (ya validado al entrar).
///
/// The `p` recipient of a kind 24133 event (already validated
/// on the way in), or null when it has no `p` tag.
String? remoteSigningRecipient(Evento evento) {
  for (final t in evento.tags) {
    if (t.length >= 2 && t[0] == 'p') return t[1];
  }
  return null;
}

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !valor.contains(RegExp(r'\s'));
}

/// Tags de ruteo genéricos que pueden acompañar al `p`.
/// Generic routing tags that may accompany the `p` tag.
const _tagsRuteo = {'expiration', 'nonce', '-'};

/// null si no es 24133 o si está bien formado; motivo si no.
///
/// Why [evento] is not a well-formed kind 24133, or null when
/// it is not kind 24133 at all or when it is well formed: a
/// valid NIP-44 v2 payload in `content`, exactly one `p` tag
/// with a hex64 recipient other than the author (optional
/// ws/wss relay hint), and no tags beyond generic routing
/// ones. The returned reason is ready to send back in an
/// `OK`/`CLOSED` message.
String? invalidRemoteSigningReason(Evento evento) {
  if (!isRemoteSigning(evento.kind)) return null;
  String invalido(String detalle) => 'invalid: $detalle (NIP-46)';
  if (!esPayloadNip44Valido(evento.content)) {
    return invalido('kind 24133 sin payload NIP-44 v2 válido en content');
  }
  String? destinatario;
  for (final tag in evento.tags) {
    if (tag.isEmpty) return invalido('tag vacío en kind 24133');
    if (tag[0] == 'p') {
      if (destinatario != null) {
        return invalido('kind 24133 con más de un tag p: '
            'un solo destinatario');
      }
      if (tag.length < 2 || tag.length > 3 || !esHexMinuscula(tag[1], 64)) {
        return invalido('tag p de kind 24133 debe ser pubkey '
            'hex64 con relay hint opcional');
      }
      if (tag.length == 3 && !_urlRelayValida(tag[2])) {
        return invalido('relay hint de p en kind 24133 no es ws(s)');
      }
      destinatario = tag[1];
    } else if (!_tagsRuteo.contains(tag[0])) {
      return invalido('tag ${tag[0]} en kind 24133: solo va el '
          'p al destinatario y tags de ruteo');
    }
  }
  if (destinatario == null) {
    return invalido('kind 24133 sin tag p al destinatario');
  }
  if (destinatario == evento.pubkey) {
    return invalido('kind 24133 p-tagueado a su propio autor');
  }
  return null;
}
