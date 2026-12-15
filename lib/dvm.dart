/// NIP-90, parte relay: Data Vending Machines. Pedido de
/// trabajo kind 5000-5999, resultado kind 6000-6999 (siempre
/// pedido + 1000) y feedback kind 7000. La spec hoy está
/// marcada `unrecommended` (prefiere micro-estándares por
/// caso de uso), pero el tráfico 5000-7000 sigue existiendo;
/// el relay no ejecuta trabajos ni cobra: valida la forma,
/// guarda, difunde y filtra por `#e`/`#p`/`#t` como cualquier
/// evento regular.
///
/// Pedido: todos los tags son opcionales según la spec, pero
/// si vienen van con su forma: `i` entrada con tipo MUST
/// `url`/`event`/`job`/`text` (url http(s); event/job id
/// hex64, con relay hint ws(s) y marcador opcionales),
/// `output` un solo MIME, `param` clave/valor, `bid` un solo
/// máximo en millisats, `relays` URLs ws(s) sin repetir
/// donde responder, `p` proveedores preferidos hex64 sin
/// repetir. Sin cifrar el `content` va vacío (los datos van
/// en los tags); con tag `encrypted` el content es el payload
/// cifrado (forma NIP-04 de la spec, o NIP-44 v2 como usan
/// clientes actuales, sin descifrar), tiene que haber `p` al
/// proveedor y ningún `i`/`param` en texto plano que lo
/// filtre.
///
/// Resultado: payload en `content` no vacío, un solo `e` al
/// pedido y un solo `p` al cliente; `request` opcional con el
/// pedido stringificado tiene que ser un evento firmado de
/// verdad, kind 5000-5999, coherente con `e`/`p` y con
/// resultado = pedido + 1000 (y bien formado él mismo). `i`
/// repite la entrada original (con tipo si lo trae, misma
/// forma que en el pedido); `amount` opcional en millisats
/// positivos con bolt11 opcional. Con `encrypted` el payload
/// va cifrado y sin `i` en claro, como pide la spec.
///
/// Feedback 7000: un solo `status`
/// payment-required/processing/error/success/partial con
/// info extra opcional, un solo `e`/`p` al pedido/cliente y
/// `amount` como en el resultado; payment-required exige
/// `amount` (es la señal de que sin pago no sigue). El
/// content va vacío o con payload parcial; con `encrypted`,
/// cifrado. Cancelar un pedido es kind 5 (NIP-09), ya cubierto.
/// Tags desconocidos pasan.
///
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

import 'evento.dart';
import 'nip44.dart';
import 'limites.dart';

/// El 5128 cae en el rango de pedidos pero es el snapshot de
/// manifiesto nsite NIP-5A, no un trabajo DVM.
///
/// Whether [kind] is a NIP-90 DVM kind: a job request
/// (5000-5999), a result (6000-6999) or feedback (7000).
/// Kind 5128 falls in the request range but is the NIP-5A
/// nsite manifest snapshot, not a DVM job, so it is
/// excluded.
bool esDvm(int kind) => kind >= 5000 && kind <= 7000 && kind != 5128;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _enteroCanonico = RegExp(r'^(0|[1-9]\d*)$');
final _mime = RegExp(r'^[a-z][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$');
final _claveParam = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$');
final _bolt11 = RegExp(r'^ln(bc|tb|bcrt|tbs)[0-9a-z]+$');
const _tiposEntrada = {'url', 'event', 'job', 'text'};
const _estados = {
  'payment-required',
  'processing',
  'error',
  'success',
  'partial',
};

String _invalido(String detalle) => 'invalid: $detalle (NIP-90)';

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

bool _url(String valor, Set<String> esquemas) {
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

/// Forma NIP-04: `<base64>?iv=<base64 de 16 bytes>`, canónico
/// y cifrado múltiplo de bloque AES (16). Misma regla que
/// billetera.dart para el legacy de NIP-47.
bool _esPayloadNip04(String payload) {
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

bool _esPayloadCifrado(String payload) =>
    _esPayloadNip04(payload) || esPayloadNip44Valido(payload);

/// Tag `encrypted`: a lo sumo uno y pelado. Devuelve si el
/// evento declara payload cifrado, o el motivo si está mal.
(Object?, String?) _cifrado(Evento evento) {
  final tags = _tags(evento, 'encrypted');
  if (tags.isEmpty) return (false, null);
  if (tags.length > 1 || tags.single.length != 1) {
    return (
      null,
      _invalido('tag encrypted debe ser uno solo y '
          'sin elementos: ["encrypted"]')
    );
  }
  return (true, null);
}

/// Entradas `i`. En el pedido el tipo es obligatorio (MUST de
/// la spec); en el resultado el ejemplo trae solo el dato,
/// así que el tipo es opcional pero si viene se valida igual.
String? _motivoEntradas(Evento evento, {required bool exigeTipo}) {
  final vistos = <String>{};
  for (final tag in _tags(evento, 'i')) {
    if (tag.length < 2 || tag.length > 5 || tag[1].isEmpty) {
      return _invalido('tag i debe ser ["i", <dato>, <tipo>, '
          '<relay>, <marcador>]');
    }
    if (!vistos.add(tag.join('\x00'))) {
      return _invalido('tag i repetido en trabajo DVM');
    }
    if (tag.length == 2) {
      if (exigeTipo) {
        return _invalido('tag i de pedido sin tipo '
            '(url/event/job/text)');
      }
      continue;
    }
    final tipo = tag[2];
    if (!_tiposEntrada.contains(tipo)) {
      return _invalido('tipo de entrada i "$tipo" no es '
          'url/event/job/text');
    }
    if (tipo == 'url' && !_url(tag[1], {'http', 'https'})) {
      return _invalido('entrada i de tipo url no es URL http(s)');
    }
    if ((tipo == 'event' || tipo == 'job') && !_hex64.hasMatch(tag[1])) {
      return _invalido('entrada i de tipo $tipo no es id hex64');
    }
    if (tag.length >= 4 && tag[3].isNotEmpty && !_url(tag[3], {'ws', 'wss'})) {
      return _invalido('relay de la entrada i no es ws(s)');
    }
    if (tag.length == 5 && tag[4].isEmpty) {
      return _invalido('marcador de la entrada i vacío');
    }
  }
  return null;
}

/// Tags `p` hex64 sin repetir, hint ws(s) opcional.
String? _motivoProveedores(Evento evento) {
  final vistos = <String>{};
  for (final tag in _tags(evento, 'p')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length == 3 &&
            tag[2].isNotEmpty &&
            !_url(tag[2], {'ws', 'wss'}))) {
      return _invalido('tag p de DVM debe ser pubkey hex64 '
          'con relay hint ws(s) opcional');
    }
    if (!vistos.add(tag[1])) {
      return _invalido('tag p repetido en trabajo DVM');
    }
  }
  return null;
}

/// Millisats canónicos: sin ceros a la izquierda ni signo.
bool _msat(String valor, {required bool positivo}) =>
    _enteroCanonico.hasMatch(valor) &&
    valor.length <= 18 &&
    (!positivo || valor != '0');

/// Tag `amount` de resultado/feedback: a lo sumo uno.
String? _motivoAmount(Evento evento) {
  final amounts = _tags(evento, 'amount');
  if (amounts.length > 1) {
    return _invalido('tag amount duplicado en DVM');
  }
  if (amounts.isEmpty) return null;
  final tag = amounts.single;
  if (tag.length < 2 ||
      tag.length > 3 ||
      !_msat(tag[1], positivo: true) ||
      (tag.length == 3 && !_bolt11.hasMatch(tag[2]))) {
    return _invalido('tag amount debe ser millisats positivos '
        'con bolt11 ln... opcional');
  }
  return null;
}

/// `e`/`p` únicos al pedido/cliente de resultado y feedback.
/// Devuelve (idPedido, pubkeyCliente) o el motivo.
((String, String)?, String?) _pedidoYCliente(Evento evento) {
  final es = _tags(evento, 'e');
  if (es.length != 1 ||
      es.single.length < 2 ||
      es.single.length > 3 ||
      !_hex64.hasMatch(es.single[1]) ||
      (es.single.length == 3 &&
          es.single[2].isNotEmpty &&
          !_url(es.single[2], {'ws', 'wss'}))) {
    return (
      null,
      _invalido('resultado/feedback DVM exige un solo tag e '
          'al pedido, id hex64 con hint ws(s) opcional')
    );
  }
  final ps = _tags(evento, 'p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      ps.single.length > 3 ||
      !_hex64.hasMatch(ps.single[1]) ||
      (ps.single.length == 3 &&
          ps.single[2].isNotEmpty &&
          !_url(ps.single[2], {'ws', 'wss'}))) {
    return (
      null,
      _invalido('resultado/feedback DVM exige un solo tag p '
          'al cliente, pubkey hex64 con hint ws(s) opcional')
    );
  }
  return ((es.single[1], ps.single[1]), null);
}

/// Tag `request` con el pedido stringificado: evento firmado
/// de verdad, coherente con `e`/`p`; en un resultado además
/// kind resultado = pedido + 1000.
String? _motivoRequest(Evento evento, String idPedido, String pubkeyCliente) {
  final requests = _tags(evento, 'request');
  if (requests.isEmpty) return null;
  if (requests.length > 1 || requests.single.length != 2) {
    return _invalido('tag request debe ser uno solo con el '
        'pedido stringificado');
  }
  Object? crudo;
  try {
    crudo = jsonDecodeAcotado(requests.single[1]);
  } on FormatException {
    return _invalido('tag request no es JSON del pedido');
  }
  final pedido = Evento.desdeJson(crudo);
  if (pedido == null || pedido.validar() != null) {
    return _invalido('tag request no es un evento firmado válido');
  }
  if (pedido.kind < 5000 || pedido.kind > 5999) {
    return _invalido('tag request no es un pedido kind 5000-5999');
  }
  if (pedido.id != idPedido || pedido.pubkey != pubkeyCliente) {
    return _invalido('tag request no coincide con los tags '
        'e/p del resultado');
  }
  if (evento.kind >= 6000 &&
      evento.kind <= 6999 &&
      evento.kind != pedido.kind + 1000) {
    return _invalido('kind de resultado ${evento.kind} no es '
        'pedido ${pedido.kind} + 1000');
  }
  return motivoDvmInvalido(pedido);
}

String? _motivoPedido(Evento evento, bool cifrado) {
  final entradas = _motivoEntradas(evento, exigeTipo: true);
  if (entradas != null) return entradas;
  final proveedores = _motivoProveedores(evento);
  if (proveedores != null) return proveedores;

  final outputs = _tags(evento, 'output');
  if (outputs.length > 1 ||
      (outputs.isNotEmpty &&
          (outputs.single.length != 2 || !_mime.hasMatch(outputs.single[1])))) {
    return _invalido('tag output debe ser un solo MIME '
        '(p. ej. text/plain)');
  }
  for (final tag in _tags(evento, 'param')) {
    if (tag.length != 3 || !_claveParam.hasMatch(tag[1])) {
      return _invalido('tag param debe ser ["param", <clave>, '
          '<valor>]');
    }
  }
  final bids = _tags(evento, 'bid');
  if (bids.length > 1 ||
      (bids.isNotEmpty &&
          (bids.single.length != 2 ||
              !_msat(bids.single[1], positivo: false)))) {
    return _invalido('tag bid debe ser un solo máximo en '
        'millisats');
  }
  final relays = <String>{};
  for (final tag in _tags(evento, 'relays')) {
    if (tag.length < 2) {
      return _invalido('tag relays sin ninguna URL ws(s)');
    }
    for (final url in tag.sublist(1)) {
      if (!_url(url, {'ws', 'wss'})) {
        return _invalido('tag relays con URL que no es ws(s): $url');
      }
      if (!relays.add(url)) {
        return _invalido('relay repetido en tag relays: $url');
      }
    }
  }

  if (cifrado) {
    if (_tags(evento, 'p').isEmpty) {
      return _invalido('pedido cifrado sin tag p al proveedor '
          'con quien se cifró');
    }
    if (_tags(evento, 'i').isNotEmpty || _tags(evento, 'param').isNotEmpty) {
      return _invalido('pedido cifrado con i/param en texto '
          'plano: van dentro del payload cifrado');
    }
    if (!_esPayloadCifrado(evento.content)) {
      return _invalido('pedido cifrado sin payload NIP-04/'
          'NIP-44 válido en content');
    }
  } else if (evento.content.isNotEmpty) {
    return _invalido('pedido DVM sin cifrar con content no '
        'vacío: los datos van en tags i/param');
  }
  return null;
}

String? _motivoResultado(Evento evento, bool cifrado) {
  final (pedidoCliente, motivo) = _pedidoYCliente(evento);
  if (motivo != null) return motivo;
  final (idPedido, pubkeyCliente) = pedidoCliente!;
  final request = _motivoRequest(evento, idPedido, pubkeyCliente);
  if (request != null) return request;
  final entradas = _motivoEntradas(evento, exigeTipo: false);
  if (entradas != null) return entradas;
  final amount = _motivoAmount(evento);
  if (amount != null) return amount;

  if (cifrado) {
    if (_tags(evento, 'i').isNotEmpty) {
      return _invalido('resultado cifrado con tag i en texto '
          'plano');
    }
    if (!_esPayloadCifrado(evento.content)) {
      return _invalido('resultado cifrado sin payload NIP-04/'
          'NIP-44 válido en content');
    }
  } else if (evento.content.isEmpty) {
    return _invalido('resultado DVM sin payload en content');
  }
  return null;
}

String? _motivoFeedback(Evento evento, bool cifrado) {
  final estados = _tags(evento, 'status');
  if (estados.length != 1 ||
      estados.single.length < 2 ||
      estados.single.length > 3 ||
      !_estados.contains(estados.single[1]) ||
      (estados.single.length == 3 && estados.single[2].isEmpty)) {
    return _invalido('feedback DVM exige un solo tag status '
        'payment-required/processing/error/success/partial '
        'con info extra opcional');
  }
  final (pedidoCliente, motivo) = _pedidoYCliente(evento);
  if (motivo != null) return motivo;
  final (idPedido, pubkeyCliente) = pedidoCliente!;
  final request = _motivoRequest(evento, idPedido, pubkeyCliente);
  if (request != null) return request;
  final amount = _motivoAmount(evento);
  if (amount != null) return amount;
  if (estados.single[1] == 'payment-required' &&
      _tags(evento, 'amount').isEmpty) {
    return _invalido('feedback payment-required sin tag amount '
        'con lo que hay que pagar');
  }
  if (cifrado && !_esPayloadCifrado(evento.content)) {
    return _invalido('feedback cifrado sin payload NIP-04/'
        'NIP-44 válido en content');
  }
  return null;
}

/// null si no es DVM o si está bien formado; motivo si no.
///
/// Why [evento] is a malformed NIP-90 DVM event, or `null`
/// when it is not a DVM kind at all (see [esDvm]) or when
/// it is well formed. Requests (5000-5999), results
/// (6000-6999) and feedback (7000) are each checked against
/// their own tag shapes, including the `encrypted` rules;
/// the returned reason is the `invalid: ... (NIP-90)`
/// message the relay answers with.
String? motivoDvmInvalido(Evento evento) {
  if (!esDvm(evento.kind)) return null;
  final (cifrado, motivoCifrado) = _cifrado(evento);
  if (motivoCifrado != null) return motivoCifrado;
  if (evento.kind <= 5999) return _motivoPedido(evento, cifrado as bool);
  if (evento.kind <= 6999) {
    return _motivoResultado(evento, cifrado as bool);
  }
  return _motivoFeedback(evento, cifrado as bool);
}
