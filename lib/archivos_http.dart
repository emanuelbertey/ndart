/// NIP-96 HTTP File Storage, parte relay: la lista
/// reemplazable kind 10096 de servidores de archivos del
/// autor ("Selecting a Server"), tags `server` con la URL
/// base http(s) en orden de preferencia, sin repetir
/// —tampoco disfrazado con barra final o mayúsculas en
/// esquema/host— y sin credenciales, query ni fragmento:
/// es una base a la que el cliente le agrega
/// `/.well-known/nostr/nip96.json` y las rutas de
/// subida/bajada, no la URL de un archivo. El `content`
/// no se usa pero no se rechaza si viene.
///
/// La spec está `unrecommended`, deprecada en favor de
/// NIP-B7 (Blossom): el relay NO es servidor de archivos,
/// no guarda blobs ni sirve `/.well-known/nostr/nip96.json`
/// propio; guarda/difunde la lista 10096 y los helpers de
/// cliente de abajo hablan con el servidor de archivos
/// que el autor eligió (subida con auth NIP-98, ver
/// autorizacion_http.dart). Que ese servidor exista o
/// guarde el archivo es del cliente lector; el relay no
/// descarga nada.
///
/// Helpers de cliente: URL del well-known, parseo validado
/// de su JSON (incluida la delegación de relay:
/// `delegated_to_url` exige `api_url` vacío y ningún otro
/// campo), URL de bajada/borrado/listado desde `api_url`
/// (o `download_url` si viene) y parseo de la respuesta
/// de subida con su `nip94_event` (tags `url` y `ox`
/// obligatorios, `x`/`m`/`size` opcionales).
///
/// English: NIP-96 HTTP File Storage, relay side. The relay
/// stores and broadcasts the author's replaceable kind 10096
/// file-server list (`server` tags holding base http(s) URLs
/// in order of preference, no duplicates, credentials, query
/// or fragment); it is not a file server itself and downloads
/// nothing. The spec is unrecommended in favour of NIP-B7
/// (Blossom). Client helpers below build the well-known
/// discovery URL, parse and validate its JSON (including the
/// relay delegation form), build download/delete/list URLs,
/// and parse the upload response with its `nip94_event`.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _extension = RegExp(r'^[A-Za-z0-9]{1,10}$');
final _mime = RegExp(r'^[a-z0-9!#$&^_.+\-]+/(\*|[a-z0-9!#$&^_.+\-]+)$');

String _invalido(String detalle) => 'invalid: $detalle (NIP-96)';

/// URL base de servidor válida, o null. Devuelve la forma
/// normalizada para detectar repetidos y armar rutas:
/// esquema y host en minúsculas, sin barra final en el path.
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

/// null si no es kind 10096 o si la lista está bien
/// formada; motivo de rechazo si no.
///
/// English: rejection reason for a malformed kind 10096
/// file-server list, or null when the event is not kind
/// 10096 or the list is well formed.
String? motivoArchivosHttpInvalido(Evento evento) {
  if (evento.kind != 10096) return null;
  final servidores = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'server') t
  ];
  if (servidores.isEmpty) {
    return _invalido('lista de servidores de archivos 10096 '
        'exige al menos un tag server');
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
          'de servidor de archivos: ${tag[1]}');
    }
    if (!vistos.add(base)) {
      return _invalido('servidor de archivos repetido: ${tag[1]}');
    }
  }
  return null;
}

/// Servidores de una lista 10096 en orden de preferencia
/// (vacío si el evento no es 10096).
///
/// English: the servers of a kind 10096 list in order of
/// preference (empty when the event is not kind 10096).
List<String> servidoresArchivosHttp(Evento evento) => evento.kind != 10096
    ? const []
    : [
        for (final t in evento.tags)
          if (t.length == 2 && t[0] == 'server') t[1]
      ];

/// URL del documento de descubrimiento de un servidor de
/// la lista, o null si la base no es válida.
///
/// English: discovery-document URL for a listed server, or
/// null when the base URL is not valid.
String? urlWellKnownNip96(String servidor) {
  final base = _baseNormalizada(servidor);
  return base == null ? null : '$base/.well-known/nostr/nip96.json';
}

/// Documento `/.well-known/nostr/nip96.json` ya validado.
/// Si [delegadoA] viene, es la pista de un relay que
/// delega en otro servidor: [apiUrl] es vacío y no hay
/// ningún otro campo (spec, "Relay Hints").
///
/// English: a validated `/.well-known/nostr/nip96.json`
/// document. When [delegadoA] is set, a relay is delegating
/// to another server: [apiUrl] is empty and no other field
/// is present (spec, "Relay Hints").
class ServidorArchivosHttp {
  const ServidorArchivosHttp({
    required this.apiUrl,
    this.downloadUrl,
    this.delegadoA,
    this.nipsSoportados = const [],
    this.tosUrl,
    this.tiposContenido = const [],
    this.maxBytesPlanGratis,
    this.exigeNip98PlanGratis,
  });

  /// Base de subida/borrado (y de bajada si no hay
  /// [downloadUrl]). Vacío solo si delega.
  ///
  /// English: upload/delete base (and download base when
  /// there is no [downloadUrl]). Empty only when delegating.
  final String apiUrl;

  /// Base de bajada si el servidor la declara distinta.
  ///
  /// English: download base, when the server declares a
  /// different one.
  final String? downloadUrl;

  /// Servidor al que un relay delega, si es delegación.
  ///
  /// English: the server a relay delegates to, when this is
  /// a delegation.
  final String? delegadoA;

  /// English: NIPs the server declares in supported_nips.
  final List<int> nipsSoportados;

  /// English: terms-of-service URL, when declared.
  final String? tosUrl;

  /// English: MIME content types the server accepts.
  final List<String> tiposContenido;

  /// Plan `free` si viene: tope de bytes (null = sin
  /// declarar) y si exige auth NIP-98 (default true).
  ///
  /// English: the `free` plan when present: byte cap (null
  /// means undeclared) and whether NIP-98 auth is required
  /// (defaults to true).
  final int? maxBytesPlanGratis;
  final bool? exigeNip98PlanGratis;

  /// English: true when this document only delegates to
  /// another server.
  bool get esDelegacion => delegadoA != null;

  /// Base efectiva de bajada: [downloadUrl] o [apiUrl].
  ///
  /// English: effective download base: [downloadUrl] or
  /// [apiUrl].
  String get baseDescarga =>
      (downloadUrl == null || downloadUrl!.isEmpty) ? apiUrl : downloadUrl!;
}

/// Parsea y valida el JSON del well-known; null si no
/// cierra la forma de la spec (api_url obligatorio,
/// delegación sin campos de más, URLs http(s) base,
/// supported_nips enteros, content_types MIME con
/// comodín opcional, plan free con topes sanos).
///
/// English: parses and validates the well-known JSON; null
/// when it does not match the spec shape (api_url required,
/// delegation with no extra fields, base http(s) URLs,
/// integer supported_nips, MIME content_types with an
/// optional wildcard, sane free-plan caps).
ServidorArchivosHttp? servidorArchivosHttpDesdeJson(Object? json) {
  if (json is! Map) return null;
  final apiUrl = json['api_url'];
  if (apiUrl is! String) return null;

  final delegadoA = json['delegated_to_url'];
  if (delegadoA != null) {
    // Delegación: api_url vacío, delegado http(s) base y
    // ningún otro campo, ni siquiera download_url vacío.
    if (delegadoA is! String ||
        apiUrl.isNotEmpty ||
        json.length != 2 ||
        _baseNormalizada(delegadoA) == null) {
      return null;
    }
    return ServidorArchivosHttp(apiUrl: '', delegadoA: delegadoA);
  }
  if (_baseNormalizada(apiUrl) == null) return null;

  String? urlOpcional(String clave) {
    final valor = json[clave];
    if (valor == null) return null;
    if (valor is! String) return null;
    // download_url vacío = bajar de api_url (spec).
    if (valor.isEmpty && clave == 'download_url') return '';
    return _baseNormalizada(valor) == null ? null : valor;
  }

  final downloadUrl = urlOpcional('download_url');
  if (json.containsKey('download_url') && downloadUrl == null) return null;
  final tosUrl = urlOpcional('tos_url');
  if (json.containsKey('tos_url') && tosUrl == null) return null;

  final nips = <int>[];
  final nipsJson = json['supported_nips'];
  if (nipsJson != null) {
    if (nipsJson is! List) return null;
    for (final n in nipsJson) {
      if (n is! int || n < 0) return null;
      nips.add(n);
    }
  }

  final tipos = <String>[];
  final tiposJson = json['content_types'];
  if (tiposJson != null) {
    if (tiposJson is! List) return null;
    for (final t in tiposJson) {
      if (t is! String || !_mime.hasMatch(t)) return null;
      tipos.add(t);
    }
  }

  int? maxBytes;
  bool? exigeNip98;
  final planes = json['plans'];
  if (planes != null) {
    if (planes is! Map) return null;
    final gratis = planes['free'];
    if (gratis != null) {
      if (gratis is! Map) return null;
      final tope = gratis['max_byte_size'];
      if (tope != null) {
        if (tope is! int || tope <= 0) return null;
        maxBytes = tope;
      }
      final exige = gratis['is_nip98_required'];
      if (exige != null) {
        if (exige is! bool) return null;
        exigeNip98 = exige;
      }
      final expiracion = gratis['file_expiration'];
      if (expiracion != null &&
          (expiracion is! List ||
              expiracion.length != 2 ||
              expiracion.any((d) => d is! int || d < 0))) {
        return null;
      }
    }
  }

  return ServidorArchivosHttp(
    apiUrl: apiUrl,
    downloadUrl: downloadUrl,
    nipsSoportados: nips,
    tosUrl: tosUrl,
    tiposContenido: tipos,
    maxBytesPlanGratis: maxBytes,
    exigeNip98PlanGratis: exigeNip98,
  );
}

String? _urlDeHash(String base, String hash, String? extension) {
  final normalizada = _baseNormalizada(base);
  if (normalizada == null || !_hex64.hasMatch(hash)) return null;
  if (extension != null && !_extension.hasMatch(extension)) return null;
  return '$normalizada/$hash${extension == null ? '' : '.$extension'}';
}

/// URL estándar de bajada `GET &lt;download|api&gt;/&lt;sha256&gt;(.ext)`;
/// el hash es el del archivo ORIGINAL (`ox`), no el del
/// transformado. Null si base/hash/extensión no cierran.
///
/// English: standard download URL, built from the download
/// (or api) base plus the SHA-256 of the ORIGINAL file
/// (`ox`), not of the transformed one. Null when the base,
/// hash or extension do not check out.
String? urlDescargaNip96(ServidorArchivosHttp servidor, String hashOriginal,
        {String? extension}) =>
    servidor.esDelegacion
        ? null
        : _urlDeHash(servidor.baseDescarga, hashOriginal, extension);

/// URL de borrado `DELETE &lt;api&gt;/&lt;sha256&gt;(.ext)` (auth
/// NIP-98; solo el dueño, y si varios subieron el mismo
/// hash solo sale de la lista de dueños).
///
/// English: delete URL (NIP-98 auth; owner only, and when
/// several users uploaded the same hash it only leaves the
/// owners list).
String? urlBorradoNip96(ServidorArchivosHttp servidor, String hashOriginal,
        {String? extension}) =>
    servidor.esDelegacion
        ? null
        : _urlDeHash(servidor.apiUrl, hashOriginal, extension);

/// URL de listado propio `GET &lt;api&gt;?page=x&amp;count=y`
/// (auth NIP-98).
///
/// English: own-files listing URL (NIP-98 auth), with
/// optional page and count.
String? urlListadoNip96(ServidorArchivosHttp servidor,
    {int pagina = 0, int cantidad = 0}) {
  if (servidor.esDelegacion || pagina < 0 || cantidad < 0) return null;
  final base = _baseNormalizada(servidor.apiUrl);
  if (base == null) return null;
  final query = [
    if (pagina > 0) 'page=$pagina',
    if (cantidad > 0) 'count=$cantidad',
  ];
  return query.isEmpty ? base : '$base?${query.join('&')}';
}

/// Respuesta de subida ya validada: `status` success con
/// su `nip94_event` (tags `url`/`ox` obligatorios) o
/// error sin evento.
///
/// English: a validated upload response: `status` success
/// with its `nip94_event` (`url`/`ox` tags required), or an
/// error without an event.
class RespuestaSubidaNip96 {
  const RespuestaSubidaNip96({
    required this.exito,
    required this.mensaje,
    this.url,
    this.hashOriginal,
    this.hashGuardado,
    this.mime,
    this.tamano,
  });

  /// English: true when the upload succeeded.
  final bool exito;

  /// English: human-readable message from the server.
  final String mensaje;

  /// URL de bajada y SHA-256 del original (`ox`); en
  /// éxito siempre vienen. [hashGuardado] (`x`) es el del
  /// archivo tras transformar: igual a [hashOriginal] si
  /// el servidor no transformó nada.
  ///
  /// English: download URL and SHA-256 of the original
  /// (`ox`); always present on success. [hashGuardado]
  /// (`x`) is the hash after transformation: equal to
  /// [hashOriginal] when the server transformed nothing.
  final String? url;
  final String? hashOriginal;
  final String? hashGuardado;

  /// English: MIME type of the stored file (`m` tag).
  final String? mime;

  /// English: size in bytes of the stored file (`size` tag).
  final int? tamano;
}

/// Parsea la respuesta JSON de subida; null si no cierra
/// (status desconocido, éxito sin nip94_event o sin
/// url/ox sanos, x que no es hex64, size no numérico).
///
/// English: parses the upload JSON response; null when it
/// does not check out (unknown status, success without a
/// nip94_event or without sane url/ox, non-hex64 x,
/// non-numeric size).
RespuestaSubidaNip96? respuestaSubidaNip96DesdeJson(Object? json) {
  if (json is! Map) return null;
  final status = json['status'];
  final mensaje = json['message'];
  if (status is! String || mensaje is! String) return null;
  if (status == 'error') {
    return RespuestaSubidaNip96(exito: false, mensaje: mensaje);
  }
  if (status != 'success') return null;
  final evento = json['nip94_event'];
  if (evento is! Map || evento['tags'] is! List) return null;
  String? tag(String nombre) {
    String? valor;
    for (final t in evento['tags'] as List) {
      if (t is! List || t.length < 2 || t[0] != nombre) continue;
      if (valor != null || t[1] is! String) return null;
      valor = t[1] as String;
    }
    return valor;
  }

  final url = tag('url');
  final ox = tag('ox');
  // url es de archivo, no base: alcanza http(s) con host.
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      url!.contains(RegExp(r'\s')) ||
      ox == null ||
      !_hex64.hasMatch(ox)) {
    return null;
  }
  final x = tag('x');
  if (x != null && !_hex64.hasMatch(x)) return null;
  final mime = tag('m');
  if (mime != null && !_mime.hasMatch(mime)) return null;
  int? tamano;
  final size = tag('size');
  if (size != null) {
    tamano = int.tryParse(size);
    if (tamano == null || tamano < 0) return null;
  }
  return RespuestaSubidaNip96(
    exito: true,
    mensaje: mensaje,
    url: url,
    hashOriginal: ox,
    hashGuardado: x,
    mime: mime,
    tamano: tamano,
  );
}
