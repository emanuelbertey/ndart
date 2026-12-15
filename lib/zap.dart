/// NIP-57 zaps Lightning, parte relay: el zap request kind
/// 9734 va directo al callback LNURL del destinatario y nunca
/// se publica en relays (el handler lo rechaza, como el sello
/// 13 de NIP-59); lo que el relay guarda, difunde y filtra
/// por `#p`/`#e`/`#a` es el zap receipt kind 9735 que firma
/// el servidor LNURL tras el pago.
///
/// Un receipt bien formado trae `content` vacío, un solo
/// `bolt11`, un solo `description` (el JSON del zap request
/// 9734 firmado), un solo `p` destinatario y, opcionales,
/// `preimage`, `P` remitente y el `e`/`a` copiados del
/// request. Acá se verifica todo lo verificable sin salir
/// del relay: el bolt11 es bech32 con checksum válido, su
/// monto HRP coincide con el tag `amount` del request, el
/// campo `h` de la factura es el SHA-256 del `description`
/// exacto y, si viene `preimage`, su SHA-256 es el
/// payment_hash (campo `p`) de la factura. El request
/// embebido tiene que ser un 9734 real (id y firma Schnorr
/// verifican) con un solo `p` igual al del receipt, tag
/// `relays` con URLs ws(s) donde publicar el receipt,
/// `amount` en millisats y `lnurl` bech32 de una URL
/// http(s) opcionales, y `e`/`a` coherentes con los del
/// receipt. Que el firmante del receipt sea el
/// `nostrPubkey` que anuncia el LNURL y que la factura se
/// haya pagado de verdad lo decide el cliente: el relay no
/// conoce ese LNURL ni la red Lightning.
///
/// También se valida el tag `zap` de zap splits donde
/// aparezca (en el evento a zapear): pubkey hex64, relay
/// ws(s) donde buscar su metadata y peso entero positivo
/// opcional, sin pubkey repetida. Tags desconocidos pasan.
///
/// NIP-57 Lightning zaps, relay side: the kind 9734 zap
/// request goes straight to the recipient's LNURL callback
/// and is never published on relays (the handler rejects
/// it, like the NIP-59 kind 13 seal); what the relay
/// stores, broadcasts and filters by `#p`/`#e`/`#a` is the
/// kind 9735 zap receipt the LNURL server signs after
/// payment.
///
/// A well-formed receipt carries empty `content`, a single
/// `bolt11`, a single `description` (the JSON of the
/// signed 9734 zap request), a single recipient `p` and,
/// optionally, `preimage`, sender `P` and the `e`/`a`
/// copied from the request. This checks everything that
/// can be checked without leaving the relay: the bolt11
/// is bech32 with a valid checksum, its HRP amount matches
/// the request's `amount` tag, the invoice's `h` field is
/// the SHA-256 of the exact `description` and, when a
/// `preimage` is present, its SHA-256 is the invoice's
/// payment_hash (`p` field). The embedded request must be
/// a real 9734 (id and Schnorr signature verify) with a
/// single `p` equal to the receipt's, a `relays` tag with
/// ws(s) URLs where the receipt gets published, optional
/// `amount` in millisats and `lnurl` bech32 of an http(s)
/// URL, and `e`/`a` consistent with the receipt's.
/// Whether the receipt signer is the `nostrPubkey` the
/// LNURL announces and whether the invoice was really
/// paid is up to the client: the relay knows neither that
/// LNURL nor the Lightning network.
///
/// The `zap` split tag is also validated wherever it
/// appears (on the event being zapped): hex64 pubkey,
/// ws(s) relay where to look up its metadata and an
/// optional positive integer weight, with no repeated
/// pubkey. Unknown tags pass through.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'bech32.dart';
import 'evento.dart';
import 'hex.dart';
import 'limites.dart';

/// Kind del zap request NIP-57: va al callback LNURL, no se
/// publica en relays.
///
/// Kind of the NIP-57 zap request: it goes to the LNURL
/// callback and is not published on relays.
const kindZapRequest = 9734;

/// Kind del zap receipt NIP-57: lo firma el servidor LNURL
/// tras el pago y sí se publica en relays.
///
/// Kind of the NIP-57 zap receipt: the LNURL server signs
/// it after payment and it is published on relays.
const kindZapReceipt = 9735;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _entero = RegExp(r'^\d+$');
const _charsetBolt11 = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

bool _hintRelay(String valor) {
  if (valor.isEmpty) return true; // hueco para el elemento siguiente
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _urlRelay(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

String _invalido(String detalle) => 'invalid: $detalle (NIP-57)';

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Tag `zap` de splits en cualquier kind: null si está bien.
String? _motivoZapSplit(Evento evento) {
  final vistos = <String>{};
  for (final tag in _tags(evento, 'zap')) {
    final peso = tag.length == 4 ? int.tryParse(tag[3]) : null;
    if (tag.length < 3 ||
        tag.length > 4 ||
        !_hex64.hasMatch(tag[1]) ||
        !_urlRelay(tag[2]) ||
        (tag.length == 4 &&
            (!_entero.hasMatch(tag[3]) || peso == null || peso <= 0))) {
      return _invalido('tag zap debe ser ["zap", <pubkey hex64>, '
          '<relay ws(s)>, <peso positivo opcional>]');
    }
    if (!vistos.add(tag[1])) {
      return _invalido('tag zap repetido para la misma pubkey');
    }
  }
  return null;
}

/// Factura BOLT11 parseada: monto en millisats (null si la
/// factura no trae monto), payment_hash y description_hash
/// en hex.
typedef _Factura = ({BigInt? millisats, String pago, String descripcion});

int _polymodBolt11(List<int> valores) {
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in valores) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if (((top >> i) & 1) == 1) chk ^= gen[i];
    }
  }
  return chk;
}

/// 52 caracteres bech32 (260 bits) -> 32 bytes hex, con los
/// 4 bits de relleno en cero como manda BOLT11 para los
/// campos `p`/`h`. null si el relleno no es cero.
String? _campoHash(List<int> datos) {
  if (datos.length != 52) return null;
  final bytes = <int>[];
  var acc = 0, bits = 0;
  for (final v in datos) {
    acc = (acc << 5) | v;
    bits += 5;
    while (bits >= 8) {
      bits -= 8;
      bytes.add((acc >> bits) & 0xff);
    }
  }
  if (bytes.length != 32 || (acc & ((1 << bits) - 1)) != 0) return null;
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Parsea y valida la forma BOLT11: bech32 con checksum,
/// HRP `ln<moneda>[monto][m|u|n|p]`, timestamp de 7
/// caracteres, campos etiquetados y firma de 104 al final.
/// Exige un campo `p` (payment_hash) y un campo `h`
/// (description_hash), sin campo `d`: en un zap la
/// descripción es el hash del zap request, no texto libre.
/// null si no es una factura de zap bien formada.
_Factura? _parsearBolt11(String texto) {
  if (texto != texto.toLowerCase() && texto != texto.toUpperCase()) {
    return null;
  }
  final bajo = texto.toLowerCase();
  final sep = bajo.lastIndexOf('1');
  if (sep < 3 || sep + 7 + 104 + 6 > bajo.length) return null;
  final hrp = bajo.substring(0, sep);
  final m = RegExp(r'^ln(bc|tb|bcrt|ltc)(\d{1,18})?([munp])?$').firstMatch(hrp);
  if (m == null || (m.group(3) != null && m.group(2) == null)) return null;
  BigInt? millisats;
  if (m.group(2) != null) {
    final monto = BigInt.parse(m.group(2)!);
    millisats = switch (m.group(3)) {
      'm' => monto * BigInt.from(100000000),
      'u' => monto * BigInt.from(100000),
      'n' => monto * BigInt.from(100),
      'p' => monto % BigInt.from(10) == BigInt.zero
          ? monto ~/ BigInt.from(10)
          : null,
      _ => monto * BigInt.from(100000000000),
    };
    if (millisats == null || millisats <= BigInt.zero) return null;
  }
  final datos = <int>[];
  for (final c in bajo.substring(sep + 1).split('')) {
    final v = _charsetBolt11.indexOf(c);
    if (v < 0) return null;
    datos.add(v);
  }
  final expandido = [
    ...hrp.codeUnits.map((c) => c >> 5),
    0,
    ...hrp.codeUnits.map((c) => c & 31),
  ];
  if (_polymodBolt11([...expandido, ...datos]) != 1) return null;
  // Sin los 6 de checksum: timestamp (7) + campos + firma (104).
  final cuerpo = datos.sublist(0, datos.length - 6);
  final finCampos = cuerpo.length - 104;
  String? pago;
  String? descripcion;
  var pos = 7;
  while (pos < finCampos) {
    if (pos + 3 > finCampos) return null;
    final tipo = cuerpo[pos];
    final largo = cuerpo[pos + 1] * 32 + cuerpo[pos + 2];
    final inicio = pos + 3;
    if (inicio + largo > finCampos) return null;
    final campo = cuerpo.sublist(inicio, inicio + largo);
    // Tipos BOLT11: p=1 payment_hash, d=13 descripción,
    // h=23 description_hash.
    if (tipo == 1) {
      if (pago != null) return null;
      pago = _campoHash(campo);
      if (pago == null) return null;
    } else if (tipo == 23) {
      if (descripcion != null) return null;
      descripcion = _campoHash(campo);
      if (descripcion == null) return null;
    } else if (tipo == 13) {
      return null; // descripción en texto: no es factura de zap
    }
    pos = inicio + largo;
  }
  if (pos != finCampos || pago == null || descripcion == null) return null;
  return (millisats: millisats, pago: pago, descripcion: descripcion);
}

/// Valida el zap request 9734 embebido en el `description`:
/// devuelve (request, amount en millisats o null) o el
/// motivo de rechazo como String.
Object _validarRequest(String descripcion) {
  dynamic crudo;
  try {
    crudo = jsonDecodeAcotado(descripcion);
  } catch (_) {
    return _invalido('tag description no es el JSON del zap request');
  }
  final request = Evento.desdeJson(crudo);
  if (request == null || request.kind != kindZapRequest) {
    return _invalido('tag description no es un zap request kind 9734');
  }
  final motivoFirma = request.validar();
  if (motivoFirma != null) {
    return _invalido('zap request del description no verifica: '
        '$motivoFirma');
  }
  // p destinatario: exactamente uno.
  final ps = _tags(request, 'p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      ps.single.length > 3 ||
      !_hex64.hasMatch(ps.single[1]) ||
      (ps.single.length == 3 && !_hintRelay(ps.single[2]))) {
    return _invalido('zap request con un solo tag p destinatario '
        'hex64 (hint ws(s) opcional)');
  }
  // relays: uno solo, con al menos una URL ws(s) sin repetir;
  // ahí publica el servidor LNURL el receipt.
  final relays = _tags(request, 'relays');
  if (relays.length != 1 || relays.single.length < 2) {
    return _invalido('zap request con un solo tag relays con al '
        'menos un relay donde publicar el receipt');
  }
  final urls = relays.single.sublist(1);
  if (urls.any((u) => !_urlRelay(u)) || urls.toSet().length != urls.length) {
    return _invalido('tag relays del zap request con URLs ws(s) '
        'sin repetir');
  }
  // amount opcional en millisats (+ bolt11 opcional de la
  // forma extendida, solo se le valida la forma).
  BigInt? amount;
  final amounts = _tags(request, 'amount');
  if (amounts.length > 1) {
    return _invalido('zap request con tag amount duplicado');
  }
  if (amounts.isNotEmpty) {
    final tag = amounts.single;
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_entero.hasMatch(tag[1]) ||
        tag[1].length > 18) {
      return _invalido('tag amount del zap request en millisats '
          'enteros');
    }
    amount = BigInt.parse(tag[1]);
    if (amount <= BigInt.zero) {
      return _invalido('tag amount del zap request debe ser positivo');
    }
    if (tag.length == 3 && _parsearBolt11(tag[2]) == null) {
      return _invalido('bolt11 del tag amount del zap request mal '
          'formado');
    }
  }
  // lnurl opcional: bech32 con prefijo lnurl de una URL http(s).
  final lnurls = _tags(request, 'lnurl');
  if (lnurls.length > 1) {
    return _invalido('zap request con tag lnurl duplicado');
  }
  if (lnurls.isNotEmpty) {
    final tag = lnurls.single;
    if (tag.length != 2) {
      return _invalido('tag lnurl del zap request debe ser '
          '["lnurl", <bech32>]');
    }
    try {
      final (hrp, bytes) = bech32Decodificar(tag[1]);
      final uri = Uri.tryParse(utf8.decode(bytes));
      if (hrp != 'lnurl' ||
          uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return _invalido('tag lnurl del zap request no es bech32 '
            'lnurl de una URL http(s)');
      }
    } catch (_) {
      return _invalido('tag lnurl del zap request no es bech32 '
          'lnurl de una URL http(s)');
    }
  }
  // e/a opcionales, a lo sumo uno de cada uno.
  final es = _tags(request, 'e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 ||
              es.single.length > 4 ||
              !_hex64.hasMatch(es.single[1]) ||
              (es.single.length >= 3 && !_hintRelay(es.single[2])) ||
              (es.single.length == 4 &&
                  es.single[3].isNotEmpty &&
                  !_hex64.hasMatch(es.single[3]))))) {
    return _invalido('zap request con a lo sumo un tag e hex64 '
        'con hints opcionales');
  }
  final as = _tags(request, 'a');
  if (as.length > 1 ||
      (as.isNotEmpty &&
          (as.single.length < 2 ||
              as.single.length > 3 ||
              !_coordenada.hasMatch(as.single[1]) ||
              int.parse(_coordenada.firstMatch(as.single[1])!.group(1)!) >
                  65535 ||
              (as.single.length == 3 && !_hintRelay(as.single[2]))))) {
    return _invalido('zap request con a lo sumo un tag a '
        'coordenada kind:pubkey:d con hint ws(s) opcional');
  }
  return (request: request, amount: amount);
}

/// null si no es zap ni trae tag `zap`, o si está bien
/// formado; motivo de rechazo si no. El kind 9734 no se
/// valida acá: el handler lo rechaza por no publicarse en
/// relays, tenga la forma que tenga.
///
/// Null when the event is not a zap and carries no `zap`
/// tag, or when it is well formed; otherwise the
/// rejection reason. Kind 9734 is not validated here: the
/// handler rejects it for not being published on relays,
/// whatever its shape.
String? motivoZapInvalido(Evento evento) {
  // Sin tag zap ni receipt no hay nada que validar: no
  // escanear los tags de cada EVENT (ver Evento.nombresTags).
  if (evento.kind != kindZapReceipt && !evento.tieneTag('zap')) {
    return null;
  }
  final motivoSplit = _motivoZapSplit(evento);
  if (motivoSplit != null) return motivoSplit;
  if (evento.kind != kindZapReceipt) return null;

  if (evento.content.isNotEmpty) {
    return _invalido('zap receipt con content vacío');
  }
  // Tags únicos obligatorios/opcionales del receipt.
  List<String>? unico(String nombre, {required bool obligatorio}) {
    final encontrados = _tags(evento, nombre);
    if (encontrados.length > 1 || (obligatorio && encontrados.isEmpty)) {
      return null;
    }
    return encontrados.isEmpty ? const [] : encontrados.single;
  }

  final bolt11 = unico('bolt11', obligatorio: true);
  final description = unico('description', obligatorio: true);
  final p = unico('p', obligatorio: true);
  final preimage = unico('preimage', obligatorio: false);
  final remitente = unico('P', obligatorio: false);
  final e = unico('e', obligatorio: false);
  final a = unico('a', obligatorio: false);
  if (bolt11 == null) {
    return _invalido('zap receipt con un solo tag bolt11');
  }
  if (description == null) {
    return _invalido('zap receipt con un solo tag description');
  }
  if (p == null) {
    return _invalido('zap receipt con un solo tag p destinatario');
  }
  if (preimage == null || remitente == null || e == null || a == null) {
    return _invalido('zap receipt con a lo sumo un tag '
        'preimage/P/e/a de cada uno');
  }
  if (bolt11.length != 2 || description.length != 2) {
    return _invalido('tags bolt11/description del zap receipt '
        'deben ser [nombre, valor]');
  }
  if (p.length < 2 ||
      p.length > 3 ||
      !_hex64.hasMatch(p[1]) ||
      (p.length == 3 && !_hintRelay(p[2]))) {
    return _invalido('tag p del zap receipt debe ser pubkey hex64 '
        'con hint ws(s) opcional');
  }
  if (remitente.isNotEmpty &&
      (remitente.length != 2 || !_hex64.hasMatch(remitente[1]))) {
    return _invalido('tag P del zap receipt debe ser la pubkey '
        'hex64 del remitente');
  }
  if (e.isNotEmpty &&
      (e.length < 2 ||
          e.length > 4 ||
          !_hex64.hasMatch(e[1]) ||
          (e.length >= 3 && !_hintRelay(e[2])) ||
          (e.length == 4 && e[3].isNotEmpty && !_hex64.hasMatch(e[3])))) {
    return _invalido('tag e del zap receipt debe ser id hex64 '
        'con hints opcionales');
  }
  if (a.isNotEmpty &&
      (a.length < 2 ||
          a.length > 3 ||
          !_coordenada.hasMatch(a[1]) ||
          int.parse(_coordenada.firstMatch(a[1])!.group(1)!) > 65535 ||
          (a.length == 3 && !_hintRelay(a[2])))) {
    return _invalido('tag a del zap receipt debe ser coordenada '
        'kind:pubkey:d con hint ws(s) opcional');
  }
  if (preimage.isNotEmpty &&
      (preimage.length != 2 || !_hex64.hasMatch(preimage[1]))) {
    return _invalido('tag preimage del zap receipt debe ser '
        'hex64');
  }

  // La factura: forma BOLT11, h = sha256(description) y, con
  // preimage, sha256(preimage) = payment_hash.
  final factura = _parsearBolt11(bolt11[1]);
  if (factura == null) {
    return _invalido('tag bolt11 no es una factura BOLT11 de zap '
        'bien formada (bech32, campos p/h)');
  }
  final hashDescripcion =
      sha256.convert(utf8.encode(description[1])).toString();
  if (factura.descripcion != hashDescripcion) {
    return _invalido('el description_hash de la factura no es el '
        'SHA-256 del tag description');
  }
  if (preimage.isNotEmpty &&
      sha256.convert(hexABytes(preimage[1])).toString() != factura.pago) {
    return _invalido('el SHA-256 del preimage no es el '
        'payment_hash de la factura');
  }

  // El request embebido y su coherencia con el receipt.
  final validado = _validarRequest(description[1]);
  if (validado is String) return validado;
  final (:request, :amount) = validado as ({Evento request, BigInt? amount});
  if (_tags(request, 'p').single[1] != p[1]) {
    return _invalido('el tag p del receipt no coincide con el '
        'destinatario del zap request');
  }
  if (remitente.isNotEmpty && remitente[1] != request.pubkey) {
    return _invalido('el tag P del receipt no es el autor del '
        'zap request');
  }
  final eRequest = _tags(request, 'e');
  if ((e.isEmpty) != eRequest.isEmpty ||
      (e.isNotEmpty && e[1] != eRequest.single[1])) {
    return _invalido('el tag e del receipt no coincide con el '
        'del zap request');
  }
  final aRequest = _tags(request, 'a');
  if ((a.isEmpty) != aRequest.isEmpty ||
      (a.isNotEmpty && a[1] != aRequest.single[1])) {
    return _invalido('el tag a del receipt no coincide con el '
        'del zap request');
  }
  if (amount != null && factura.millisats != amount) {
    return _invalido('el monto de la factura '
        '(${factura.millisats} millisats) no coincide con el '
        'tag amount del zap request ($amount)');
  }
  return null;
}
