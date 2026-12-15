/// NIP-04, parte relay: mensaje directo cifrado legacy kind 4.
///
/// La spec está deprecada en favor de NIP-17 (gift wrap), pero
/// sigue en uso (clientes viejos, checkout de mercado NIP-15) y
/// su propio aviso de seguridad dice que solo debe usarse con
/// relays que usen AUTH para restringir quién baja los kind 4:
/// el contenido va cifrado AES-256-CBC con la x compartida ECDH,
/// pero autor, destinatario y hora quedan en claro. Este relay
/// hace eso: el kind 4 se guarda, pero solo se sirve (REQ,
/// COUNT, NEG y difusión en vivo) a su autor o a su destinatario
/// autenticados con NIP-42; pedirlo sin auth es auth-required y
/// un filtro amplio anónimo no lo ve (con pista `auth` NIP-67).
/// Publicar no exige auth, como en NIP-46/47: el payload va
/// cifrado al destinatario y exigirla solo rompe clientes
/// legacy, sin frenar spam de claves descartables.
///
/// Forma validada sin descifrar (el relay no tiene la clave de
/// nadie): `content` = `<base64 cifrado>?iv=<base64 iv>`, con
/// cifrado múltiplo de bloque AES (16) y de al menos un bloque,
/// iv de 16 bytes, todo base64 canónico; un solo tag `p` al
/// destinatario (hex64, relay hint ws/wss opcional; puede ser el
/// propio autor: nota a uno mismo legacy) y a lo sumo un tag `e`
/// al mensaje anterior de la conversación. Otros tags filtrarían
/// metadatos en claro (asunto, hashtags, menciones): solo pasan
/// además los de ruteo genéricos (`expiration` NIP-40, `nonce`
/// NIP-13, `-` NIP-70).
///
/// NIP-04, relay side: legacy encrypted direct message, kind 4.
///
/// The spec is deprecated in favor of NIP-17 (gift wrap), but
/// it is still in use (old clients, NIP-15 marketplace
/// checkout) and its own security notice says it should only
/// be used with relays that use AUTH to restrict who can
/// download kind 4 events: the content is AES-256-CBC
/// encrypted with the ECDH shared x, but author, recipient
/// and time stay in clear text. This relay does that: kind 4
/// is stored, but only served (REQ, COUNT, NEG and live
/// broadcast) to its author or its recipient authenticated
/// with NIP-42; asking for it without auth is auth-required
/// and a broad anonymous filter does not see it (with the
/// NIP-67 `auth` hint). Publishing does not require auth, as
/// in NIP-46/47: the payload is encrypted to the recipient
/// and requiring it only breaks legacy clients, without
/// stopping spam from throwaway keys.
///
/// Shape validated without decrypting (the relay holds
/// nobody's key): `content` is the base64 ciphertext, then
/// `?iv=`, then the base64 iv, with ciphertext a multiple of
/// the AES block size (16) and at least one block, a 16-byte
/// iv, all canonical base64; a single `p` tag to the
/// recipient (hex64, optional ws/wss relay hint; it may be
/// the author themself: a legacy note to self) and at most
/// one `e` tag to the previous message in the conversation.
/// Other tags would leak clear-text metadata (subject,
/// hashtags, mentions): only the generic routing tags also
/// pass (`expiration` NIP-40, `nonce` NIP-13, `-` NIP-70).
library;

import 'dart:convert';

import 'evento.dart';
import 'hex.dart';

/// Kind de mensaje directo cifrado NIP-04.
///
/// Kind of a NIP-04 encrypted direct message.
const kindMensajeDirecto = 4;

/// Whether [kind] is a NIP-04 encrypted direct message.
bool esMensajeDirecto(int kind) => kind == kindMensajeDirecto;

/// ¿El filtro pide explícitamente kind 4? (sin kinds no cuenta:
/// un REQ amplio no se rechaza, el portón SQL lo oculta).
///
/// Whether the filter explicitly asks for kind 4 (no kinds
/// does not count: a broad REQ is not rejected, the SQL gate
/// hides it).
bool pideMensajeDirecto(Iterable<int>? kinds) =>
    kinds != null && kinds.any(esMensajeDirecto);

/// Destinatario `p` de un kind 4 (ya validado al entrar).
///
/// The `p` recipient of a kind 4 event (already validated on
/// entry), or null if it has no `p` tag.
String? destinatarioMensajeDirecto(Evento evento) {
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

/// Forma NIP-04: `<base64 cifrado>?iv=<base64 iv de 16 bytes>`,
/// base64 canónico y cifrado múltiplo de bloque AES (16).
bool _esPayloadNip04Valido(String payload) {
  final partes = payload.split('?iv=');
  if (partes.length != 2) return false;
  try {
    final cifrado = base64.decode(partes[0]);
    final iv = base64.decode(partes[1]);
    return cifrado.length >= 16 &&
        cifrado.length % 16 == 0 &&
        iv.length == 16 &&
        base64.encode(cifrado) == partes[0] &&
        base64.encode(iv) == partes[1];
  } on FormatException {
    return false;
  }
}

/// Tags de ruteo genéricos que pueden acompañar al `p`/`e`.
const _tagsRuteo = {'expiration', 'nonce', '-'};

/// null si no es kind 4 o si está bien formado; motivo si no.
///
/// Null if [evento] is not kind 4 or is well formed;
/// otherwise the reason it is invalid, as an `invalid: ...`
/// message naming NIP-04.
String? motivoMensajeDirectoInvalido(Evento evento) {
  if (!esMensajeDirecto(evento.kind)) return null;
  String invalido(String detalle) => 'invalid: $detalle (NIP-04)';
  if (!_esPayloadNip04Valido(evento.content)) {
    return invalido('kind 4 sin payload NIP-04 válido en content '
        '(<base64 cifrado>?iv=<base64 iv>)');
  }
  String? destinatario;
  var anteriores = 0;
  for (final tag in evento.tags) {
    if (tag.isEmpty) return invalido('tag vacío en kind 4');
    if (tag[0] == 'p') {
      if (destinatario != null) {
        return invalido('kind 4 con más de un tag p: '
            'un solo destinatario');
      }
      if (tag.length < 2 || tag.length > 3 || !esHexMinuscula(tag[1], 64)) {
        return invalido('tag p de kind 4 debe ser pubkey '
            'hex64 con relay hint opcional');
      }
      if (tag.length == 3 && !_urlRelayValida(tag[2])) {
        return invalido('relay hint de p en kind 4 no es ws(s)');
      }
      destinatario = tag[1];
    } else if (tag[0] == 'e') {
      anteriores++;
      if (anteriores > 1) {
        return invalido('kind 4 con más de un tag e: '
            'un solo mensaje anterior');
      }
      if (tag.length < 2 || tag.length > 3 || !esHexMinuscula(tag[1], 64)) {
        return invalido('tag e de kind 4 debe ser id '
            'hex64 con relay hint opcional');
      }
      if (tag.length == 3 && !_urlRelayValida(tag[2])) {
        return invalido('relay hint de e en kind 4 no es ws(s)');
      }
    } else if (!_tagsRuteo.contains(tag[0])) {
      return invalido('tag ${tag[0]} en kind 4: solo va el '
          'p al destinatario, el e anterior y tags de ruteo');
    }
  }
  if (destinatario == null) {
    return invalido('kind 4 sin tag p al destinatario');
  }
  return null;
}
