/// NIP-B7 Blossom, parte relay: la lista reemplazable
/// kind 10063 de servidores Blossom del autor (BUD-03).
/// Exige al menos un tag `server` con la URL base completa
/// http(s) del servidor, en orden de preferencia (el
/// primero es el más confiable: el orden se guarda tal
/// cual y la difusión/consulta lo preservan). Sin servidor
/// repetido —tampoco disfrazado con barra final o
/// mayúsculas en esquema/host— y sin credenciales, query
/// ni fragmento: es una base a la que el cliente le
/// agrega `/<sha256>`, no una URL de blob. El `content`
/// no se usa (BUD-03) pero no se rechaza si viene: puede
/// traer ítems privados cifrados de NIP-51, que el relay
/// no lee. Que el servidor exista o guarde el blob es
/// del cliente lector; el relay no descarga nada.
///
/// Helpers de cliente (BUD-03): de una URL de blob se
/// extrae la ÚLTIMA aparición de 64 hex (el sha256) y se
/// arman las URLs alternativas en los servidores de la
/// lista del autor, en orden, conservando la extensión
/// si la URL original terminaba en `<hash>.<ext>`.
///
/// NIP-B7 Blossom, relay side: the author's replaceable
/// kind 10063 list of Blossom servers (BUD-03).
/// It requires at least one `server` tag holding the
/// full http(s) base URL of a server, in preference
/// order (the first one is the most trusted: the order
/// is stored as given and diffusion/queries preserve
/// it). No repeated server -- not even disguised with a
/// trailing slash or upper-case scheme/host -- and no
/// credentials, query or fragment: it is a base to
/// which the client appends a slash plus the sha256,
/// not a blob URL. The `content` is unused (BUD-03) but
/// is not rejected when present: it may carry private
/// encrypted NIP-51 items, which the relay does not
/// read. Whether the server exists or holds the blob is
/// up to the reading client; the relay downloads
/// nothing.
///
/// Client helpers (BUD-03): from a blob URL, the LAST
/// occurrence of 64 hex chars (the sha256) is extracted
/// and the alternative URLs are built on the servers in
/// the author's list, in order, keeping the extension
/// when the original URL ended in hash-dot-extension.
library;

import 'evento.dart';

final _hex64EnTexto = RegExp(r'[0-9a-f]{64}');
final _extension = RegExp(r'^[A-Za-z0-9]{1,10}$');

String _invalido(String detalle) => 'invalid: $detalle (NIP-B7)';

/// URL base de servidor Blossom válida, o null. Devuelve
/// la forma normalizada para detectar repetidos: esquema
/// y host en minúsculas, sin barra final en el path.
String? _baseNormalizada(String valor) {
  if (valor.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(valor);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final puerto = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host.toLowerCase()}$puerto$path';
}

/// null si no es kind 10063 o si la lista está bien
/// formada; motivo de rechazo si no.
///
/// Null when [evento] is not kind 10063 or when the list
/// is well formed; otherwise the rejection reason.
String? motivoBlossomInvalido(Evento evento) {
  if (evento.kind != 10063) return null;
  final servidores = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'server') t
  ];
  if (servidores.isEmpty) {
    return _invalido('lista Blossom 10063 exige al menos '
        'un tag server');
  }
  final vistos = <String>{};
  for (final tag in servidores) {
    if (tag.length != 2) {
      return _invalido('tag server debe ser '
          '["server", "<URL http(s) del servidor>"]');
    }
    final base = _baseNormalizada(tag[1]);
    if (base == null) {
      return _invalido('tag server no es URL base http(s) '
          'de servidor Blossom: ${tag[1]}');
    }
    if (!vistos.add(base)) {
      return _invalido('servidor Blossom repetido: ${tag[1]}');
    }
  }
  return null;
}

/// Servidores de una lista 10063 en orden de preferencia
/// (vacío si el evento no es 10063).
///
/// The servers of a kind 10063 list, in preference order
/// (empty when the event is not kind 10063).
List<String> servidoresBlossom(Evento evento) => evento.kind != 10063
    ? const []
    : [
        for (final t in evento.tags)
          if (t.length == 2 && t[0] == 'server') t[1]
      ];

/// Sha256 de una URL de blob: la última aparición de 64
/// hex en minúsculas (BUD-03), o null si no hay.
///
/// The sha256 of a blob URL: the last occurrence of 64
/// lower-case hex chars (BUD-03), or null when there is
/// none.
String? hashBlossomDeUrl(String url) {
  String? ultimo;
  for (final m in _hex64EnTexto.allMatches(url)) {
    ultimo = m.group(0);
  }
  return ultimo;
}

/// URLs alternativas para recuperar el blob de [url] en
/// los [servidores] de la lista del autor, en orden y sin
/// repetir base: `<servidor>/<hash>` más la extensión si
/// la URL original terminaba en `<hash>.<ext>`. Vacío si
/// la URL no trae hash.
///
/// Alternative URLs to fetch the blob at [url] from the
/// [servidores] in the author's list, in order and
/// without repeating a base: server base, slash, hash,
/// plus the extension when the original URL ended in
/// hash-dot-extension. Empty when the URL carries no
/// hash.
List<String> urlsBlossomAlternativas(String url, List<String> servidores) {
  final hash = hashBlossomDeUrl(url);
  if (hash == null) return const [];
  var sufijo = '';
  final finHash = url.lastIndexOf(hash) + hash.length;
  if (finHash < url.length && url[finHash] == '.') {
    final ext = url.substring(finHash + 1).split(RegExp(r'[/?#]')).first;
    if (_extension.hasMatch(ext)) sufijo = '.$ext';
  }
  final urls = <String>[];
  final vistos = <String>{};
  for (final servidor in servidores) {
    final base = _baseNormalizada(servidor);
    if (base == null || !vistos.add(base)) continue;
    urls.add('$base/$hash$sufijo');
  }
  return urls;
}
