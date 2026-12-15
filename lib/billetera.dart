/// NIP-47, parte relay: Nostr Wallet Connect (NWC).
///
/// Cliente y servicio de billetera se hablan por el relay con
/// eventos cifrados de punta a punta: el relay no es la
/// billetera, no tiene la clave de conexión de nadie y no
/// descifra pedidos ni respuestas.
///
/// Kinds del núcleo actual de la spec:
/// - 13194 info (reemplazable, público): capacidades en
///   `content` separadas por espacio y tags `encryption`
///   (`nip44_v2`/`nip04`) y `extensions` (`02 03 ...`). Se
///   acepta también el tag legacy `notifications` de la spec
///   anterior, para no romper servicios viejos.
/// - 23194 pedido y 23195 respuesta (efímeros): un solo tag
///   `p` al destinatario, respuesta con un solo tag `e` al
///   pedido, tag `encryption` opcional de un solo esquema
///   (en el pedido, sin tag vale NIP-04 como manda la spec
///   por compatibilidad; en la respuesta, que se cifra con
///   el esquema pedido y no siempre lo declara, sin tag se
///   acepta cualquiera de los dos) y `content` con la forma
///   del esquema: payload NIP-44 v2 o `<base64>?iv=<base64>`
///   NIP-04, validado sin descifrar.
/// - 23196/23197 notificaciones de la extensión/legacy
///   (NIP-04 / NIP-44 respectivamente): mismo trato privado,
///   para que no queden difundidas a cualquier suscripto.
///
/// Privacidad, igual que NIP-46: pedido/respuesta/notificación
/// se difunden en vivo solo a su destinatario autenticado
/// (NIP-42), pedirlos sin auth es auth-required y, por
/// efímeros, no se guardan (REQ posterior vacío, COUNT 0).
/// Quién le pide pagar a qué billetera y cuándo es metadato
/// sensible aunque el contenido vaya cifrado. Publicar no
/// exige auth: la clave de conexión es descartable por diseño
/// y exigirla solo rompería clientes.
///
/// NIP-47, relay side: Nostr Wallet Connect (NWC).
///
/// A wallet client and a wallet service talk through the
/// relay with end-to-end encrypted events: the relay is not
/// the wallet, holds nobody's connection key, and decrypts
/// neither requests nor responses.
///
/// Kinds in the current core of the spec:
/// - 13194 info (replaceable, public): capabilities in
///   `content`, separated by single spaces, plus
///   `encryption` (`nip44_v2`/`nip04`) and `extensions`
///   (`02 03 ...`) tags. The legacy `notifications` tag from
///   the earlier spec is also accepted, so old services do
///   not break.
/// - 23194 request and 23195 response (ephemeral): a single
///   `p` tag to the recipient, the response with a single
///   `e` tag to its request, an optional single-scheme
///   `encryption` tag (on a request, no tag means NIP-04, as
///   the spec mandates for compatibility; on a response,
///   which is encrypted with the requested scheme and does
///   not always declare it, no tag accepts either scheme),
///   and `content` shaped like that scheme: a NIP-44 v2
///   payload or the NIP-04 form with an `iv` parameter,
///   validated without decrypting.
/// - 23196/23197 extension/legacy notifications (NIP-04 and
///   NIP-44 respectively): the same private treatment, so
///   they are never broadcast to any subscriber.
///
/// Privacy, as in NIP-46: requests, responses and
/// notifications are diffused live only to their
/// authenticated recipient (NIP-42), asking for them
/// without auth is auth-required and, being ephemeral, they
/// are not stored (a later REQ is empty, COUNT is 0). Who
/// asks which wallet to pay, and when, is sensitive metadata
/// even though the content is encrypted. Publishing needs
/// no auth: the connection key is disposable by design and
/// requiring it would only break clients.
library;

import 'dart:convert';

import 'evento.dart';
import 'hex.dart';
import 'nip44.dart';

/// Kind 13194: public, replaceable wallet-service info
/// (capabilities, encryption schemes, extensions).
const kindInfoBilletera = 13194;

/// Kind 23194: ephemeral, encrypted wallet request.
const kindPedidoBilletera = 23194;

/// Kind 23195: ephemeral, encrypted wallet response.
const kindRespuestaBilletera = 23195;

/// Kind 23196: ephemeral wallet notification, NIP-04 form.
const kindNotificacionBilleteraNip04 = 23196;

/// Kind 23197: ephemeral wallet notification, NIP-44 form.
const kindNotificacionBilleteraNip44 = 23197;

/// Kinds privados/efímeros de NIP-47 (no el info público).
///
/// The private, ephemeral NIP-47 kinds (not the public info
/// kind): requests, responses and notifications, diffused
/// only to their authenticated recipient and never stored.
const kindsPrivadosBilletera = {
  kindPedidoBilletera,
  kindRespuestaBilletera,
  kindNotificacionBilleteraNip04,
  kindNotificacionBilleteraNip44,
};

/// Whether [kind] is any NIP-47 kind, info included.
bool esBilletera(int kind) =>
    kind == kindInfoBilletera || kindsPrivadosBilletera.contains(kind);

/// Whether [kind] is a private NIP-47 kind (request,
/// response or notification), as opposed to public info.
bool esPrivadoBilletera(int kind) => kindsPrivadosBilletera.contains(kind);

/// ¿El filtro pide explícitamente kinds privados de billetera?
/// (sin kinds no cuenta: un REQ amplio no se rechaza, la
/// difusión oculta).
///
/// Whether a filter explicitly asks for private wallet
/// kinds. A filter without kinds does not count: a broad
/// REQ is not rejected, diffusion simply hides them.
bool pideBilletera(Iterable<int>? kinds) =>
    kinds != null && kinds.any(esPrivadoBilletera);

/// Destinatario `p` de un evento privado (ya validado).
///
/// The `p`-tag recipient of a private event (already
/// validated), or null when it has none.
String? destinatarioBilletera(Evento evento) {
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

final _tokenCapacidad = RegExp(r'^[a-z][a-z0-9_]*$');
final _tokenExtension = RegExp(r'^[0-9]{2}$');
const _esquemas = {'nip44_v2', 'nip04'};

/// Tokens separados por un solo espacio, sin repetir, todos
/// con la forma pedida. null si está bien.
String? _motivoTokens(String valor, RegExp forma, String que) {
  if (valor.isEmpty || valor.trim() != valor || valor.contains('  ')) {
    return '$que debe ser tokens separados por un espacio';
  }
  final tokens = valor.split(' ');
  if (tokens.toSet().length != tokens.length) {
    return '$que con tokens repetidos';
  }
  for (final t in tokens) {
    if (!forma.hasMatch(t)) return '$que con token inválido: $t';
  }
  return null;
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

/// Tags de ruteo genéricos que pueden acompañar.
const _tagsRuteo = {'expiration', 'nonce', '-'};

String? _motivoInfoInvalido(Evento evento, String Function(String) invalido) {
  final motivoContent =
      _motivoTokens(evento.content, _tokenCapacidad, 'content de kind 13194');
  if (motivoContent != null) return invalido(motivoContent);
  final vistos = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty) return invalido('tag vacío en kind 13194');
    final nombre = tag[0];
    if (_tagsRuteo.contains(nombre)) continue;
    if (!{'encryption', 'extensions', 'notifications', 'alt'}
        .contains(nombre)) {
      return invalido('tag $nombre en kind 13194: solo encryption, '
          'extensions, notifications (legacy) o alt');
    }
    if (!vistos.add(nombre)) {
      return invalido('kind 13194 con más de un tag $nombre');
    }
    if (tag.length != 2) {
      return invalido('tag $nombre de kind 13194 lleva un solo valor');
    }
    if (nombre == 'alt') {
      if (tag[1].trim().isEmpty) {
        return invalido('tag alt de kind 13194 vacío');
      }
      continue;
    }
    final forma = nombre == 'extensions' ? _tokenExtension : _tokenCapacidad;
    final motivo = _motivoTokens(tag[1], forma, 'tag $nombre de kind 13194');
    if (motivo != null) return invalido(motivo);
    if (nombre == 'encryption') {
      for (final esquema in tag[1].split(' ')) {
        if (!_esquemas.contains(esquema)) {
          return invalido('esquema de cifrado desconocido en kind '
              '13194: $esquema (vale nip44_v2 o nip04)');
        }
      }
    }
  }
  return null;
}

String? _motivoPrivadoInvalido(
    Evento evento, String Function(String) invalido) {
  final kind = evento.kind;
  String? destinatario;
  String? esquema;
  var pedidos = 0; // tags e (solo respuesta)
  var ds = 0; // tag d legacy de respuesta multipago
  for (final tag in evento.tags) {
    if (tag.isEmpty) return invalido('tag vacío en kind $kind');
    switch (tag[0]) {
      case 'p':
        if (destinatario != null) {
          return invalido('kind $kind con más de un tag p: '
              'un solo destinatario');
        }
        if (tag.length < 2 || tag.length > 3 || !esHexMinuscula(tag[1], 64)) {
          return invalido('tag p de kind $kind debe ser pubkey '
              'hex64 con relay hint opcional');
        }
        if (tag.length == 3 && !_urlRelayValida(tag[2])) {
          return invalido('relay hint de p en kind $kind no es ws(s)');
        }
        destinatario = tag[1];
      case 'encryption':
        if (esquema != null) {
          return invalido('kind $kind con más de un tag encryption');
        }
        if (tag.length != 2 || !_esquemas.contains(tag[1])) {
          return invalido('tag encryption de kind $kind debe ser '
              'un solo esquema: nip44_v2 o nip04');
        }
        esquema = tag[1];
      case 'e':
        if (kind != kindRespuestaBilletera) {
          return invalido('tag e en kind $kind: solo la respuesta '
              '23195 referencia su pedido');
        }
        pedidos++;
        if (pedidos > 1) {
          return invalido('kind 23195 con más de un tag e: '
              'responde a un solo pedido');
        }
        if (tag.length < 2 || tag.length > 4 || !esHexMinuscula(tag[1], 64)) {
          return invalido('tag e de kind 23195 debe ser id hex64 '
              'del pedido, relay hint y pubkey opcionales');
        }
        if (tag.length >= 3 && tag[2].isNotEmpty && !_urlRelayValida(tag[2])) {
          return invalido('relay hint de e en kind 23195 no es ws(s)');
        }
        if (tag.length == 4 && !esHexMinuscula(tag[3], 64)) {
          return invalido('pubkey del tag e en kind 23195 no es hex64');
        }
      case 'd':
        // Legacy multipago: la respuesta diferenciaba por d.
        if (kind != kindRespuestaBilletera) {
          return invalido('tag d en kind $kind: solo en la respuesta');
        }
        ds++;
        if (ds > 1 || tag.length != 2 || tag[1].isEmpty) {
          return invalido('tag d de kind 23195 debe ser único y no vacío');
        }
      default:
        if (!_tagsRuteo.contains(tag[0])) {
          return invalido('tag ${tag[0]} en kind $kind: solo va el '
              'p al destinatario, encryption y tags de ruteo');
        }
    }
  }
  if (destinatario == null) {
    return invalido('kind $kind sin tag p al destinatario');
  }
  if (destinatario == evento.pubkey) {
    return invalido('kind $kind p-tagueado a su propio autor');
  }
  if (kind == kindRespuestaBilletera && pedidos == 0) {
    return invalido('kind 23195 sin tag e al pedido que responde');
  }
  // Esquema efectivo: el declarado, o el que fija el kind de
  // notificación, o NIP-04 si no hay tag (compatibilidad).
  final efectivo = esquema ??
      switch (kind) {
        kindNotificacionBilleteraNip44 => 'nip44_v2',
        _ => 'nip04',
      };
  if (kind == kindNotificacionBilleteraNip04 && efectivo != 'nip04') {
    return invalido('kind 23196 es notificación NIP-04; '
        'para NIP-44 va kind 23197');
  }
  if (kind == kindNotificacionBilleteraNip44 && efectivo != 'nip44_v2') {
    return invalido('kind 23197 es notificación NIP-44; '
        'para NIP-04 va kind 23196');
  }
  // Respuesta sin tag: va cifrada con el esquema que pidió el
  // cliente y no siempre lo declara; vale cualquiera de los dos.
  final formaOk = kind == kindRespuestaBilletera && esquema == null
      ? esPayloadNip44Valido(evento.content) ||
          _esPayloadNip04Valido(evento.content)
      : efectivo == 'nip44_v2'
          ? esPayloadNip44Valido(evento.content)
          : _esPayloadNip04Valido(evento.content);
  if (!formaOk) {
    return invalido('kind $kind sin payload $efectivo válido en content');
  }
  return null;
}

/// null si no es NIP-47 o si está bien formado; motivo si no.
///
/// Why [evento] is not a well-formed NIP-47 event, or null
/// when it is not NIP-47 at all or is well formed. Shape
/// only: encrypted payloads are checked for form, never
/// decrypted.
String? motivoBilleteraInvalida(Evento evento) {
  if (!esBilletera(evento.kind)) return null;
  String invalido(String detalle) => 'invalid: $detalle (NIP-47)';
  return evento.kind == kindInfoBilletera
      ? _motivoInfoInvalido(evento, invalido)
      : _motivoPrivadoInvalido(evento, invalido);
}
