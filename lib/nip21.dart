/// NIP-21: esquema URI `nostr:` para enlazar entidades NIP-19
/// (`nostr:npub1…`, `nostr:nprofile1…`, `nostr:nevent1…`,
/// `nostr:naddr1…`, `nostr:note1…`). Es librería de cliente, como
/// NIP-19: el relay no la exige en el `content` —una mención
/// inválida en una nota es texto libre y entra igual, tratarla es
/// del cliente lector (NIP-27)—. La única exclusión de la spec es
/// `nsec`: una clave privada nunca va en una URI compartible, así
/// que armarla o parsearla se rechaza siempre, sin devolverla.
library;

import 'nip19.dart';

/// Entidades que pueden ir tras `nostr:`: todas las de NIP-19
/// menos `nsec` (spec NIP-21). `nrelay` está deprecado en NIP-19
/// pero sigue definido, así que se acepta igual que ahí.
const _permitidas = {'npub', 'note', 'nprofile', 'nevent', 'naddr', 'nrelay'};

Nip19 _validar(String entidad) {
  final decodificada = decodificarNip19(entidad);
  if (!_permitidas.contains(decodificada.tipo)) {
    throw FormatException(
        'NIP-21: ${decodificada.tipo} no va en una URI nostr: '
        '(una clave privada nunca se comparte por enlace)');
  }
  return decodificada;
}

/// Arma la URI `nostr:` de una entidad NIP-19 ya codificada.
/// Valida checksum y forma antes de devolverla y normaliza a
/// minúsculas (bech32 en mayúsculas totales vale, pero la forma
/// canónica para compartir es minúscula).
String uriNostr(String entidadNip19) {
  final entidad = entidadNip19.trim();
  _validar(entidad);
  return 'nostr:${entidad.toLowerCase()}';
}

String uriNpub(String publicaHex) => uriNostr(codificarNpub(publicaHex));

String uriNote(String eventoIdHex) => uriNostr(codificarNote(eventoIdHex));

String uriNprofile(String publicaHex, {List<String> relays = const []}) =>
    uriNostr(codificarNprofile(publicaHex, relays: relays));

String uriNevent(String eventoIdHex,
        {List<String> relays = const [], String? autorHex, int? kind}) =>
    uriNostr(codificarNevent(eventoIdHex,
        relays: relays, autorHex: autorHex, kind: kind));

String uriNaddr(String d, String autorHex, int kind,
        {List<String> relays = const []}) =>
    uriNostr(codificarNaddr(d, autorHex, kind, relays: relays));

/// Parsea una URI `nostr:` y devuelve la entidad NIP-19
/// decodificada, o lanza [FormatException]. Estricto: el esquema
/// es `nostr:` sin `//`, sin ruta, query ni fragmento, y sin
/// blancos alrededor —eso ya no es la URI, es texto que la
/// contiene—; el esquema no distingue mayúsculas (RFC 3986) y la
/// entidad bech32 vale toda en minúsculas o toda en mayúsculas.
Nip19 decodificarUriNostr(String uri) {
  const esquema = 'nostr:';
  if (uri.length <= esquema.length ||
      uri.substring(0, esquema.length).toLowerCase() != esquema) {
    throw const FormatException('NIP-21: la URI debe empezar con nostr:');
  }
  final entidad = uri.substring(esquema.length);
  if (entidad.trim() != entidad) {
    throw const FormatException('NIP-21: blancos alrededor de la entidad');
  }
  // Ruta/query/fragmento: bech32 ya rechaza `/`, `?` y `#`, pero
  // el motivo queda claro acá y no depende del charset.
  if (entidad.contains('/') || entidad.contains('?') || entidad.contains('#')) {
    throw const FormatException(
        'NIP-21: sin ruta, query ni fragmento tras nostr:');
  }
  return _validar(entidad);
}

/// ¿Es [uri] una URI `nostr:` válida (sin `nsec`)?
bool esUriNostr(String uri) {
  try {
    decodificarUriNostr(uri);
    return true;
  } on FormatException {
    return false;
  }
}
