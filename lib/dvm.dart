/// NIP-90, relay side: Data Vending Machines. A job request
/// is kind 5000-5999, its result is kind 6000-6999 (always
/// request + 1000) and feedback is kind 7000. The spec is
/// currently marked `unrecommended` (it prefers per-use-case
/// micro-standards), but 5000-7000 traffic still exists; the
/// relay neither runs jobs nor charges for them: it checks
/// the shape, stores, broadcasts and filters by `#e`, `#p`
/// and `#t` like any regular event.
///
/// Request: every tag is optional per the spec, but when
/// present it must keep its shape: `i` input with a required
/// type `url`, `event`, `job` or `text` (http(s) URL;
/// hex64 id for event/job, with optional ws(s) relay hint
/// and marker), a single `output` MIME type, `param`
/// key/value pairs, a single `bid` cap in millisats,
/// `relays` with unique ws(s) URLs to answer on, and `p`
/// preferred providers as unique hex64 pubkeys. Unencrypted,
/// `content` stays empty (the data rides in the tags); with
/// an `encrypted` tag the content is the encrypted payload
/// (the spec's NIP-04 shape, or NIP-44 v2 as current clients
/// use, never decrypted here), a `p` tag to the provider is
/// required and no plaintext `i` or `param` may leak it.
///
/// Result: the payload in a non-empty `content`, a single
/// `e` tag to the request and a single `p` tag to the
/// customer; an optional `request` tag with the stringified
/// request must be a genuinely signed event, kind
/// 5000-5999, consistent with `e` and `p`, with result =
/// request + 1000 (and itself well formed). An `i` tag
/// repeats the original input (type optional, same shape as
/// in the request); `amount` is optional, positive
/// millisats with an optional bolt11 invoice. With
/// `encrypted` the payload is encrypted and no plaintext
/// `i` tag is allowed, as the spec asks.
///
/// Feedback 7000: a single `status` tag
/// (payment-required, processing, error, success or
/// partial) with optional extra info, a single `e` and `p`
/// to the request and customer, and `amount` as in the
/// result; payment-required demands `amount` (it is the
/// signal that nothing proceeds without payment). Content
/// is empty or a partial payload; with `encrypted`, it is
/// encrypted. Cancelling a request is kind 5 (NIP-09),
/// already covered. Unknown tags pass through.
library;

import 'dart:convert';

import 'event.dart';
import 'nip44.dart';
import 'limits.dart';

/// Whether [kind] is a NIP-90 DVM kind: a job request
/// (5000-5999), a result (6000-6999) or feedback (7000).
/// Kind 5128 falls in the request range but is the NIP-5A
/// nsite manifest snapshot, not a DVM job, so it is
/// excluded.
bool isDvm(int kind) => kind >= 5000 && kind <= 7000 && kind != 5128;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _canonicalInteger = RegExp(r'^(0|[1-9]\d*)$');
final _mime = RegExp(r'^[a-z][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$');
final _paramKey = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$');
final _bolt11 = RegExp(r'^ln(bc|tb|bcrt|tbs)[0-9a-z]+$');
const _inputTypes = {'url', 'event', 'job', 'text'};
const _statuses = {
  'payment-required',
  'processing',
  'error',
  'success',
  'partial',
};

String _invalid(String detail) => 'invalid: $detail (NIP-90)';

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

bool _url(String value, Set<String> schemes) {
  if (value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

/// NIP-04 shape: `<base64>?iv=<base64 of 16 bytes>`, canonical,
/// with the ciphertext a multiple of the AES block size (16).
/// Same rule as wallet.dart for the NIP-47 legacy format.
bool _isNip04Payload(String payload) {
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

bool _isEncryptedPayload(String payload) =>
    _isNip04Payload(payload) || isValidNip44Payload(payload);

/// `encrypted` tag: at most one, and bare. Returns whether the
/// event declares an encrypted payload, or the reason when it
/// is malformed.
(Object?, String?) _encryptedTag(Event event) {
  final tags = _tags(event, 'encrypted');
  if (tags.isEmpty) return (false, null);
  if (tags.length > 1 || tags.single.length != 1) {
    return (
      null,
      _invalid(
        'tag encrypted debe ser uno solo y '
        'sin elementos: ["encrypted"]',
      ),
    );
  }
  return (true, null);
}

/// `i` inputs. In a request the type is required (a spec
/// MUST); in a result the example carries only the data, so
/// the type is optional but validated the same way when
/// present.
String? _inputsReason(Event event, {required bool requiresType}) {
  final seen = <String>{};
  for (final tag in _tags(event, 'i')) {
    if (tag.length < 2 || tag.length > 5 || tag[1].isEmpty) {
      return _invalid(
        'tag i debe ser ["i", <dato>, <tipo>, '
        '<relay>, <marcador>]',
      );
    }
    if (!seen.add(tag.join('\x00'))) {
      return _invalid('tag i repetido en trabajo DVM');
    }
    if (tag.length == 2) {
      if (requiresType) {
        return _invalid(
          'tag i de pedido sin tipo '
          '(url/event/job/text)',
        );
      }
      continue;
    }
    final type = tag[2];
    if (!_inputTypes.contains(type)) {
      return _invalid(
        'tipo de entrada i "$type" no es '
        'url/event/job/text',
      );
    }
    if (type == 'url' && !_url(tag[1], {'http', 'https'})) {
      return _invalid('entrada i de tipo url no es URL http(s)');
    }
    if ((type == 'event' || type == 'job') && !_hex64.hasMatch(tag[1])) {
      return _invalid('entrada i de tipo $type no es id hex64');
    }
    if (tag.length >= 4 && tag[3].isNotEmpty && !_url(tag[3], {'ws', 'wss'})) {
      return _invalid('relay de la entrada i no es ws(s)');
    }
    if (tag.length == 5 && tag[4].isEmpty) {
      return _invalid('marcador de la entrada i vacío');
    }
  }
  return null;
}

/// `p` tags: unique hex64, optional ws(s) hint.
String? _providersReason(Event event) {
  final seen = <String>{};
  for (final tag in _tags(event, 'p')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length == 3 &&
            tag[2].isNotEmpty &&
            !_url(tag[2], {'ws', 'wss'}))) {
      return _invalid(
        'tag p de DVM debe ser pubkey hex64 '
        'con relay hint ws(s) opcional',
      );
    }
    if (!seen.add(tag[1])) {
      return _invalid('tag p repetido en trabajo DVM');
    }
  }
  return null;
}

/// Canonical millisats: no leading zeros, no sign.
bool _msat(String value, {required bool positive}) =>
    _canonicalInteger.hasMatch(value) &&
    value.length <= 18 &&
    (!positive || value != '0');

/// `amount` tag of a result/feedback: at most one.
String? _amountReason(Event event) {
  final amounts = _tags(event, 'amount');
  if (amounts.length > 1) {
    return _invalid('tag amount duplicado en DVM');
  }
  if (amounts.isEmpty) return null;
  final tag = amounts.single;
  if (tag.length < 2 ||
      tag.length > 3 ||
      !_msat(tag[1], positive: true) ||
      (tag.length == 3 && !_bolt11.hasMatch(tag[2]))) {
    return _invalid(
      'tag amount debe ser millisats positivos '
      'con bolt11 ln... opcional',
    );
  }
  return null;
}

/// Unique `e`/`p` tags to the request/customer of a result
/// or feedback. Returns (requestId, customerPubkey) or the
/// reason.
((String, String)?, String?) _requestAndCustomer(Event event) {
  final eTags = _tags(event, 'e');
  if (eTags.length != 1 ||
      eTags.single.length < 2 ||
      eTags.single.length > 3 ||
      !_hex64.hasMatch(eTags.single[1]) ||
      (eTags.single.length == 3 &&
          eTags.single[2].isNotEmpty &&
          !_url(eTags.single[2], {'ws', 'wss'}))) {
    return (
      null,
      _invalid(
        'resultado/feedback DVM exige un solo tag e '
        'al pedido, id hex64 con hint ws(s) opcional',
      ),
    );
  }
  final pTags = _tags(event, 'p');
  if (pTags.length != 1 ||
      pTags.single.length < 2 ||
      pTags.single.length > 3 ||
      !_hex64.hasMatch(pTags.single[1]) ||
      (pTags.single.length == 3 &&
          pTags.single[2].isNotEmpty &&
          !_url(pTags.single[2], {'ws', 'wss'}))) {
    return (
      null,
      _invalid(
        'resultado/feedback DVM exige un solo tag p '
        'al cliente, pubkey hex64 con hint ws(s) opcional',
      ),
    );
  }
  return ((eTags.single[1], pTags.single[1]), null);
}

/// `request` tag with the stringified request: a genuinely
/// signed event, consistent with `e`/`p`; in a result also
/// result kind = request + 1000.
String? _requestTagReason(
  Event event,
  String requestId,
  String customerPubkey,
) {
  final requests = _tags(event, 'request');
  if (requests.isEmpty) return null;
  if (requests.length > 1 || requests.single.length != 2) {
    return _invalid(
      'tag request debe ser uno solo con el '
      'pedido stringificado',
    );
  }
  Object? raw;
  try {
    raw = boundedJsonDecode(requests.single[1]);
  } on FormatException {
    return _invalid('tag request no es JSON del pedido');
  }
  final requestEvent = Event.fromJson(raw);
  if (requestEvent == null || requestEvent.validate() != null) {
    return _invalid('tag request no es un evento firmado válido');
  }
  if (requestEvent.kind < 5000 || requestEvent.kind > 5999) {
    return _invalid('tag request no es un pedido kind 5000-5999');
  }
  if (requestEvent.id != requestId || requestEvent.pubkey != customerPubkey) {
    return _invalid(
      'tag request no coincide con los tags '
      'e/p del resultado',
    );
  }
  if (event.kind >= 6000 &&
      event.kind <= 6999 &&
      event.kind != requestEvent.kind + 1000) {
    return _invalid(
      'kind de resultado ${event.kind} no es '
      'pedido ${requestEvent.kind} + 1000',
    );
  }
  return invalidDvmReason(requestEvent);
}

String? _requestReason(Event event, bool encrypted) {
  final inputs = _inputsReason(event, requiresType: true);
  if (inputs != null) return inputs;
  final providers = _providersReason(event);
  if (providers != null) return providers;

  final outputs = _tags(event, 'output');
  if (outputs.length > 1 ||
      (outputs.isNotEmpty &&
          (outputs.single.length != 2 || !_mime.hasMatch(outputs.single[1])))) {
    return _invalid(
      'tag output debe ser un solo MIME '
      '(p. ej. text/plain)',
    );
  }
  for (final tag in _tags(event, 'param')) {
    if (tag.length != 3 || !_paramKey.hasMatch(tag[1])) {
      return _invalid(
        'tag param debe ser ["param", <clave>, '
        '<valor>]',
      );
    }
  }
  final bids = _tags(event, 'bid');
  if (bids.length > 1 ||
      (bids.isNotEmpty &&
          (bids.single.length != 2 ||
              !_msat(bids.single[1], positive: false)))) {
    return _invalid(
      'tag bid debe ser un solo máximo en '
      'millisats',
    );
  }
  final relays = <String>{};
  for (final tag in _tags(event, 'relays')) {
    if (tag.length < 2) {
      return _invalid('tag relays sin ninguna URL ws(s)');
    }
    for (final url in tag.sublist(1)) {
      if (!_url(url, {'ws', 'wss'})) {
        return _invalid('tag relays con URL que no es ws(s): $url');
      }
      if (!relays.add(url)) {
        return _invalid('relay repetido en tag relays: $url');
      }
    }
  }

  if (encrypted) {
    if (_tags(event, 'p').isEmpty) {
      return _invalid(
        'pedido cifrado sin tag p al proveedor '
        'con quien se cifró',
      );
    }
    if (_tags(event, 'i').isNotEmpty || _tags(event, 'param').isNotEmpty) {
      return _invalid(
        'pedido cifrado con i/param en texto '
        'plano: van dentro del payload cifrado',
      );
    }
    if (!_isEncryptedPayload(event.content)) {
      return _invalid(
        'pedido cifrado sin payload NIP-04/'
        'NIP-44 válido en content',
      );
    }
  } else if (event.content.isNotEmpty) {
    return _invalid(
      'pedido DVM sin cifrar con content no '
      'vacío: los datos van en tags i/param',
    );
  }
  return null;
}

String? _resultReason(Event event, bool encrypted) {
  final (requestCustomer, reason) = _requestAndCustomer(event);
  if (reason != null) return reason;
  final (requestId, customerPubkey) = requestCustomer!;
  final request = _requestTagReason(event, requestId, customerPubkey);
  if (request != null) return request;
  final inputs = _inputsReason(event, requiresType: false);
  if (inputs != null) return inputs;
  final amount = _amountReason(event);
  if (amount != null) return amount;

  if (encrypted) {
    if (_tags(event, 'i').isNotEmpty) {
      return _invalid(
        'resultado cifrado con tag i en texto '
        'plano',
      );
    }
    if (!_isEncryptedPayload(event.content)) {
      return _invalid(
        'resultado cifrado sin payload NIP-04/'
        'NIP-44 válido en content',
      );
    }
  } else if (event.content.isEmpty) {
    return _invalid('resultado DVM sin payload en content');
  }
  return null;
}

String? _feedbackReason(Event event, bool encrypted) {
  final statusTags = _tags(event, 'status');
  if (statusTags.length != 1 ||
      statusTags.single.length < 2 ||
      statusTags.single.length > 3 ||
      !_statuses.contains(statusTags.single[1]) ||
      (statusTags.single.length == 3 && statusTags.single[2].isEmpty)) {
    return _invalid(
      'feedback DVM exige un solo tag status '
      'payment-required/processing/error/success/partial '
      'con info extra opcional',
    );
  }
  final (requestCustomer, reason) = _requestAndCustomer(event);
  if (reason != null) return reason;
  final (requestId, customerPubkey) = requestCustomer!;
  final request = _requestTagReason(event, requestId, customerPubkey);
  if (request != null) return request;
  final amount = _amountReason(event);
  if (amount != null) return amount;
  if (statusTags.single[1] == 'payment-required' &&
      _tags(event, 'amount').isEmpty) {
    return _invalid(
      'feedback payment-required sin tag amount '
      'con lo que hay que pagar',
    );
  }
  if (encrypted && !_isEncryptedPayload(event.content)) {
    return _invalid(
      'feedback cifrado sin payload NIP-04/'
      'NIP-44 válido en content',
    );
  }
  return null;
}

/// Why [event] is a malformed NIP-90 DVM event, or `null`
/// when it is not a DVM kind at all (see [isDvm]) or when
/// it is well formed. Requests (5000-5999), results
/// (6000-6999) and feedback (7000) are each checked against
/// their own tag shapes, including the `encrypted` rules;
/// the returned reason is the `invalid: ... (NIP-90)`
/// message the relay answers with.
String? invalidDvmReason(Event event) {
  if (!isDvm(event.kind)) return null;
  final (encrypted, encryptedReason) = _encryptedTag(event);
  if (encryptedReason != null) return encryptedReason;
  if (event.kind <= 5999) return _requestReason(event, encrypted as bool);
  if (event.kind <= 6999) {
    return _resultReason(event, encrypted as bool);
  }
  return _feedbackReason(event, encrypted as bool);
}
