/// NIP-05, parte relay: identificador DNS en la metadata.
///
/// En kind 0 el campo `nip05` trae un identificador tipo
/// correo, `<local-part>@<domain>`: el cliente pide
/// `https://<domain>/.well-known/nostr.json?name=<local-part>`
/// y comprueba que `names[local-part]` sea la pubkey del
/// evento. Esa comprobación es del cliente contra el dominio
/// del usuario; el relay no descarga nada (descargar URL que
/// manda un evento sería SSRF) ni puede atestiguar identidad.
///
/// Acá se valida solo la forma, para que lo guardado sea un
/// identificador que un cliente pueda resolver: un solo `@`,
/// local-part solo con `a-z0-9-_.` (MUST de la spec; por eso
/// mayúsculas en el local-part se rechazan, no se normalizan:
/// el evento firmado no se reescribe), sin punto inicial,
/// final ni doble, y dominio hostname real (etiquetas
/// alfanuméricas con guiones internos, al menos dos, TLD no
/// numérico; mayúsculas valen, DNS no distingue caso). Sin
/// puerto ni ruta: la spec arma la URL con el dominio tal
/// cual. `_@domain` es el identificador raíz y entra.
///
/// `nip05` vacío entra: es como los clientes retiran el
/// identificador al editar el perfil, igual que `picture`
/// vacío en NIP-24. La misma forma se exige en el `content`
/// tipo metadata de la ficha 31990 (NIP-89), que reusa
/// [esIdentificadorNip05Valido].
///
/// NIP-05, relay side: DNS identifier in profile metadata.
///
/// In kind 0 the `nip05` field carries an email-like
/// identifier, `<local-part>@<domain>`: the client requests
/// `https://<domain>/.well-known/nostr.json?name=<local-part>`
/// and checks that `names[local-part]` is the event's pubkey.
/// That check is the client's, against the user's domain; the
/// relay downloads nothing (fetching a URL sent by an event
/// would be SSRF) and cannot attest identity.
///
/// Only the shape is validated here, so what gets stored is
/// an identifier a client can resolve: exactly one `@`,
/// local-part using only `a-z0-9-_.` (a MUST in the spec; so
/// uppercase in the local-part is rejected, not normalized:
/// a signed event is never rewritten), no leading, trailing
/// or double dot, and a real hostname as domain
/// (alphanumeric labels with inner hyphens, at least two,
/// non-numeric TLD; uppercase is fine, DNS is
/// case-insensitive). No port or path: the spec builds the
/// URL from the domain as-is. `_@domain` is the root
/// identifier and is accepted.
///
/// An empty `nip05` is accepted: that is how clients remove
/// the identifier when editing a profile, just like an empty
/// `picture` in NIP-24. The same shape is required in the
/// metadata-like `content` of the kind 31990 handler card
/// (NIP-89), which reuses [esIdentificadorNip05Valido].
library;


import 'evento.dart';
import 'limites.dart';

final _localPart = RegExp(r'^[a-z0-9._-]+$');
final _etiqueta = RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$');
final _soloDigitos = RegExp(r'^\d+$');

/// true si [valor] es un identificador NIP-05 bien formado:
/// `<local-part>@<domain>` resoluble por un cliente.
///
/// True when [valor] is a well-formed NIP-05 identifier: a
/// `<local-part>@<domain>` a client can resolve.
bool esIdentificadorNip05Valido(String valor) {
  final partes = valor.split('@');
  if (partes.length != 2) return false;
  final local = partes[0];
  final dominio = partes[1];
  if (local.isEmpty || local.length > 64) return false;
  if (!_localPart.hasMatch(local)) return false;
  if (local.startsWith('.') || local.endsWith('.')) return false;
  if (local.contains('..')) return false;
  if (dominio.isEmpty || dominio.length > 253) return false;
  final etiquetas = dominio.split('.');
  if (etiquetas.length < 2) return false;
  for (final etiqueta in etiquetas) {
    if (etiqueta.isEmpty || etiqueta.length > 63) return false;
    if (!_etiqueta.hasMatch(etiqueta)) return false;
  }
  // TLD de una letra o todo numérico no es un dominio público:
  // sería una IP o un nombre interno, no un identificador DNS.
  // A one-letter or all-numeric TLD is not a public domain:
  // it would be an IP or an internal name, not a DNS id.
  final tld = etiquetas.last;
  if (tld.length < 2 || _soloDigitos.hasMatch(tld)) return false;
  return true;
}

/// null si el evento está bien formado según NIP-05.
/// Solo mira kind 0; si el content no es un objeto JSON lo
/// rechaza NIP-24 (perfil.dart), acá no se duplica el error.
///
/// Null when the event is well formed per NIP-05. Only kind
/// 0 is inspected; when `content` is not a JSON object,
/// NIP-24 (perfil.dart) rejects it, so the error is not
/// duplicated here. Otherwise returns the rejection reason
/// the relay sends back to the publisher.
String? motivoIdentificadorDnsInvalido(Evento evento) {
  if (evento.kind != 0) return null;
  // Sin la clave en el texto no hay nada que parsear: la
  // mayoría de los kind 0 ni la traen y perfil.dart ya parsea.
  // Without the key in the text there is nothing to parse:
  // most kind 0 events do not carry it, and perfil.dart
  // already parses the content.
  if (!evento.content.contains('"nip05"')) return null;
  Object? datos;
  try {
    datos = jsonDecodeAcotado(evento.content);
  } catch (_) {
    return null;
  }
  if (datos is! Map<String, dynamic>) return null;
  final valor = datos['nip05'];
  if (valor == null) return null;
  if (valor is! String) {
    return 'invalid: campo nip05 de metadata kind 0 debe '
        'ser string (NIP-05)';
  }
  if (valor.isEmpty) return null;
  if (!esIdentificadorNip05Valido(valor)) {
    return 'invalid: nip05 no es un identificador DNS '
        '<local-part>@<domain> válido, local-part solo '
        'a-z0-9-_. (NIP-05)';
  }
  return null;
}
