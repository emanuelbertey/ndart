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
library;

import 'dart:convert';

import 'evento.dart';

final _localPart = RegExp(r'^[a-z0-9._-]+$');
final _etiqueta = RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$');
final _soloDigitos = RegExp(r'^\d+$');

/// true si [valor] es un identificador NIP-05 bien formado:
/// `<local-part>@<domain>` resoluble por un cliente.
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
  final tld = etiquetas.last;
  if (tld.length < 2 || _soloDigitos.hasMatch(tld)) return false;
  return true;
}

/// null si el evento está bien formado según NIP-05.
/// Solo mira kind 0; si el content no es un objeto JSON lo
/// rechaza NIP-24 (perfil.dart), acá no se duplica el error.
String? motivoIdentificadorDnsInvalido(Evento evento) {
  if (evento.kind != 0) return null;
  // Sin la clave en el texto no hay nada que parsear: la
  // mayoría de los kind 0 ni la traen y perfil.dart ya parsea.
  if (!evento.content.contains('"nip05"')) return null;
  Object? datos;
  try {
    datos = jsonDecode(evento.content);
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
