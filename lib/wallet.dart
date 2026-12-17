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

import 'event.dart';
import 'hex.dart';
import 'nip44.dart';

/// Kind 13194: public, replaceable wallet-service info
/// (capabilities, encryption schemes, extensions).
const kindInfoWallet = 13194;

/// Kind 23194: ephemeral, encrypted wallet request.
const kindRequestWallet = 23194;

/// Kind 23195: ephemeral, encrypted wallet response.
const kindResponseWallet = 23195;

/// Kind 23196: ephemeral wallet notification, NIP-04 form.
const kindNotificationWalletNip04 = 23196;

/// Kind 23197: ephemeral wallet notification, NIP-44 form.
const kindNotificationWalletNip44 = 23197;

/// The private, ephemeral NIP-47 kinds (not the public info
/// kind): requests, responses and notifications, diffused
/// only to their authenticated recipient and never stored.
const kindsPrivateWallet = {
  kindRequestWallet,
  kindResponseWallet,
  kindNotificationWalletNip04,
  kindNotificationWalletNip44,
};

/// Whether [kind] is any NIP-47 kind, info included.
bool isWallet(int kind) =>
    kind == kindInfoWallet || kindsPrivateWallet.contains(kind);

/// Whether [kind] is a private NIP-47 kind (request,
/// response or notification), as opposed to public info.
bool isPrivateWallet(int kind) => kindsPrivateWallet.contains(kind);

/// Whether a filter explicitly asks for private wallet
/// kinds. A filter without kinds does not count: a broad
/// REQ is not rejected, diffusion simply hides them.
bool requestsWallet(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isPrivateWallet);

/// The `p`-tag recipient of a private event (already
/// validated), or null when it has none.
String? walletRecipient(Event event) {
  for (final t in event.tags) {
    if (t.length >= 2 && t[0] == 'p') return t[1];
  }
  return null;
}

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

final _capabilityToken = RegExp(r'^[a-z][a-z0-9_]*$');
final _tokenExtension = RegExp(r'^[0-9]{2}$');
const _schemes = {'nip44_v2', 'nip04'};

/// Tokens separated by single spaces, without repeats, all
/// in the requested shape. Null when well formed.
String? _tokensReason(String value, RegExp shape, String what) {
  if (value.isEmpty || value.trim() != value || value.contains('  ')) {
    return '$what debe ser tokens separados por un espacio';
  }
  final tokens = value.split(' ');
  if (tokens.toSet().length != tokens.length) {
    return '$what con tokens repetidos';
  }
  for (final t in tokens) {
    if (!shape.hasMatch(t)) return '$what con token inválido: $t';
  }
  return null;
}

/// NIP-04 form: `<base64 ciphertext>?iv=<base64 16-byte iv>`,
/// canonical base64 and ciphertext a multiple of the AES
/// block size (16).
bool _isValidNip04Payload(String payload) {
  final parts = payload.split('?iv=');
  if (parts.length != 2) return false;
  try {
    final ciphertext = base64.decode(parts[0]);
    final iv = base64.decode(parts[1]);
    return ciphertext.length >= 16 &&
        ciphertext.length % 16 == 0 &&
        iv.length == 16 &&
        base64.encode(ciphertext) == parts[0] &&
        base64.encode(iv) == parts[1];
  } on FormatException {
    return false;
  }
}

/// Generic routing tags that may come along.
const _routingTags = {'expiration', 'nonce', '-'};

String? _invalidInfoReason(Event event, String Function(String) invalid) {
  final contentReason =
      _tokensReason(event.content, _capabilityToken, 'content de kind 13194');
  if (contentReason != null) return invalid(contentReason);
  final seen = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind 13194');
    final name = tag[0];
    if (_routingTags.contains(name)) continue;
    if (!{'encryption', 'extensions', 'notifications', 'alt'}.contains(name)) {
      return invalid('tag $name en kind 13194: solo encryption, '
          'extensions, notifications (legacy) o alt');
    }
    if (!seen.add(name)) {
      return invalid('kind 13194 con más de un tag $name');
    }
    if (tag.length != 2) {
      return invalid('tag $name de kind 13194 lleva un solo valor');
    }
    if (name == 'alt') {
      if (tag[1].trim().isEmpty) {
        return invalid('tag alt de kind 13194 vacío');
      }
      continue;
    }
    final shape = name == 'extensions' ? _tokenExtension : _capabilityToken;
    final reason = _tokensReason(tag[1], shape, 'tag $name de kind 13194');
    if (reason != null) return invalid(reason);
    if (name == 'encryption') {
      for (final scheme in tag[1].split(' ')) {
        if (!_schemes.contains(scheme)) {
          return invalid('esquema de cifrado desconocido en kind '
              '13194: $scheme (vale nip44_v2 o nip04)');
        }
      }
    }
  }
  return null;
}

String? _invalidPrivateReason(Event event, String Function(String) invalid) {
  final kind = event.kind;
  String? recipient;
  String? scheme;
  var requests = 0; // e tags (response only)
  var ds = 0; // legacy d tag of a multi-pay response
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind $kind');
    switch (tag[0]) {
      case 'p':
        if (recipient != null) {
          return invalid('kind $kind con más de un tag p: '
              'un solo destinatario');
        }
        if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
          return invalid('tag p de kind $kind debe ser pubkey '
              'hex64 con relay hint opcional');
        }
        if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
          return invalid('relay hint de p en kind $kind no es ws(s)');
        }
        recipient = tag[1];
      case 'encryption':
        if (scheme != null) {
          return invalid('kind $kind con más de un tag encryption');
        }
        if (tag.length != 2 || !_schemes.contains(tag[1])) {
          return invalid('tag encryption de kind $kind debe ser '
              'un solo esquema: nip44_v2 o nip04');
        }
        scheme = tag[1];
      case 'e':
        if (kind != kindResponseWallet) {
          return invalid('tag e en kind $kind: solo la respuesta '
              '23195 referencia su pedido');
        }
        requests++;
        if (requests > 1) {
          return invalid('kind 23195 con más de un tag e: '
              'responde a un solo pedido');
        }
        if (tag.length < 2 || tag.length > 4 || !isLowercaseHex(tag[1], 64)) {
          return invalid('tag e de kind 23195 debe ser id hex64 '
              'del pedido, relay hint y pubkey opcionales');
        }
        if (tag.length >= 3 && tag[2].isNotEmpty && !_isValidRelayUrl(tag[2])) {
          return invalid('relay hint de e en kind 23195 no es ws(s)');
        }
        if (tag.length == 4 && !isLowercaseHex(tag[3], 64)) {
          return invalid('pubkey del tag e en kind 23195 no es hex64');
        }
      case 'd':
        // Legacy multi-pay: the response differed by d.
        if (kind != kindResponseWallet) {
          return invalid('tag d en kind $kind: solo en la respuesta');
        }
        ds++;
        if (ds > 1 || tag.length != 2 || tag[1].isEmpty) {
          return invalid('tag d de kind 23195 debe ser único y no vacío');
        }
      default:
        if (!_routingTags.contains(tag[0])) {
          return invalid('tag ${tag[0]} en kind $kind: solo va el '
              'p al destinatario, encryption y tags de ruteo');
        }
    }
  }
  if (recipient == null) {
    return invalid('kind $kind sin tag p al destinatario');
  }
  if (recipient == event.pubkey) {
    return invalid('kind $kind p-tagueado a su propio autor');
  }
  if (kind == kindResponseWallet && requests == 0) {
    return invalid('kind 23195 sin tag e al pedido que responde');
  }
  // Effective scheme: the declared one, or the one the
  // notification kind fixes, or NIP-04 with no tag
  // (compatibility).
  final effective = scheme ??
      switch (kind) {
        kindNotificationWalletNip44 => 'nip44_v2',
        _ => 'nip04',
      };
  if (kind == kindNotificationWalletNip04 && effective != 'nip04') {
    return invalid('kind 23196 es notificación NIP-04; '
        'para NIP-44 va kind 23197');
  }
  if (kind == kindNotificationWalletNip44 && effective != 'nip44_v2') {
    return invalid('kind 23197 es notificación NIP-44; '
        'para NIP-04 va kind 23196');
  }
  // Response without a tag: it is encrypted with the scheme
  // the client requested and does not always declare it;
  // either scheme goes.
  final shapeOk = kind == kindResponseWallet && scheme == null
      ? isValidNip44Payload(event.content) ||
          _isValidNip04Payload(event.content)
      : effective == 'nip44_v2'
          ? isValidNip44Payload(event.content)
          : _isValidNip04Payload(event.content);
  if (!shapeOk) {
    return invalid('kind $kind sin payload $effective válido en content');
  }
  return null;
}

/// Why [event] is not a well-formed NIP-47 event, or null
/// when it is not NIP-47 at all or is well formed. Shape
/// only: encrypted payloads are checked for form, never
/// decrypted.
String? invalidWalletReason(Event event) {
  if (!isWallet(event.kind)) return null;
  String invalid(String detail) => 'invalid: $detail (NIP-47)';
  return event.kind == kindInfoWallet
      ? _invalidInfoReason(event, invalid)
      : _invalidPrivateReason(event, invalid);
}
