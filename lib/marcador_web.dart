/// NIP-B0, parte relay: marcadores web kind 39701
/// (direccionable: reemplaza por autor+kind+`d`, se filtra
/// por `#d`/`#t` con NIP-01/SQLite). El `d` es la URI
/// marcada y, si el esquema es https, va sin todo lo que
/// precede al hostname (`alice.blog/post`, no
/// `https://alice.blog/post`): así un cliente pide el
/// marcador de una URI con un solo `#d` canónico. Otros
/// esquemas conservan la URI completa (`http://…`,
/// `gemini://…`), porque sin esquema no se distinguirían
/// del https implícito. El `content` es la descripción
/// (puede ir vacío) y los tags de la spec son `t` temas
/// (los valida perfil.dart como hashtag, como en
/// cualquier kind), `published_at` primera publicación y
/// `title` título del enlace.
///
/// El relay valida la forma y que el `d` sea canónico
/// (host en minúscula, sin credenciales: un `d` con
/// userinfo filtraría la contraseña a cada suscripto y
/// nunca coincidiría con el `#d` que arma un cliente);
/// traer la página, resolver el título o seguir
/// redirecciones es del cliente. Las respuestas van por
/// comentarios kind 1111 (NIP-22, ya soportado con
/// raíz `A`/`K=39701`). Tags desconocidos pasan.
///
/// NIP-B0, relay side: web bookmarks of kind 39701
/// (addressable: replaced per author+kind+`d`, filtered
/// by `#d`/`#t` through NIP-01/SQLite). The `d` tag is
/// the bookmarked URI and, when the scheme is https, it
/// drops everything before the hostname
/// (`alice.blog/post`, not `https://alice.blog/post`),
/// so a client asks for a URI's bookmark with a single
/// canonical `#d`. Other schemes keep the full URI
/// (`http://…`, `gemini://…`), because without a scheme
/// they could not be told apart from implicit https.
/// The `content` is the description (it may be empty)
/// and the spec tags are `t` topics (validated as
/// hashtags by perfil.dart, as in any kind),
/// `published_at` for first publication and `title` for
/// the link title.
///
/// The relay validates the shape and that `d` is
/// canonical (lowercase host, no credentials: a `d`
/// with userinfo would leak the password to every
/// subscriber and would never match the `#d` a client
/// builds); fetching the page, resolving the title or
/// following redirects is the client's job. Replies go
/// through kind 1111 comments (NIP-22, already
/// supported with root `A`/`K=39701`). Unknown tags
/// pass through.
library;

import 'evento.dart';

final _control = RegExp(r'[\x00-\x1f\x7f]');
final _esquema = RegExp(r'^[a-z][a-z0-9+.-]*$');
final _etiquetaHost = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$');
final _digitos = RegExp(r'^(0|[1-9]\d*)$');

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

String _invalido(String detalle) => 'invalid: $detalle (NIP-B0)';

/// Host[:puerto] canónico: minúscula, etiquetas DNS o
/// IPv4, puerto 1..65535 si viene. Sin userinfo.
bool _hostCanonico(String hostPuerto) {
  var host = hostPuerto;
  final dosPuntos = hostPuerto.lastIndexOf(':');
  if (dosPuntos >= 0) {
    host = hostPuerto.substring(0, dosPuntos);
    final puerto = int.tryParse(hostPuerto.substring(dosPuntos + 1));
    if (puerto == null || puerto < 1 || puerto > 65535) return false;
  }
  if (host.isEmpty || host.length > 253 || host.contains('@')) {
    return false;
  }
  // IPv4: cuatro octetos; si todas las etiquetas son
  // números, tiene que ser una IPv4 válida y no un host
  // numérico suelto que un cliente resolvería distinto.
  final etiquetas = host.split('.');
  if (etiquetas.every((e) => int.tryParse(e) != null)) {
    return etiquetas.length == 4 &&
        etiquetas.every((e) {
          final n = int.parse(e);
          return n >= 0 && n <= 255 && e == '$n';
        });
  }
  return etiquetas.every(
      (e) => e.isNotEmpty && e.length <= 63 && _etiquetaHost.hasMatch(e));
}

/// El `d` como URI canónica de marcador, o el motivo.
String? _motivoD(String d) {
  if (d.isEmpty ||
      d.trim() != d ||
      _control.hasMatch(d) ||
      d.contains(' ') ||
      d.contains(r'\')) {
    return _invalido('tag d debe ser la URI marcada, sin '
        'espacios ni controles');
  }
  final corteEsquema = d.indexOf('://');
  if (corteEsquema >= 0) {
    final esquema = d.substring(0, corteEsquema);
    if (!_esquema.hasMatch(esquema)) {
      return _invalido('esquema de la URI del tag d en '
          'minúscula, p. ej. http://');
    }
    if (esquema == 'https') {
      return _invalido('tag d https va sin esquema ni //: '
          'solo desde el hostname');
    }
    final resto = d.substring(corteEsquema + 3);
    final finHost = resto.indexOf(RegExp(r'[/?#]'));
    final host = finHost < 0 ? resto : resto.substring(0, finHost);
    if (!_hostCanonico(host)) {
      return _invalido('hostname del tag d no es canónico '
          '(minúscula, sin credenciales, puerto válido)');
    }
    return null;
  }
  if (d.startsWith('//')) {
    return _invalido('tag d https va sin //: solo desde '
        'el hostname');
  }
  // Sin esquema = https implícito: el primer segmento es
  // el hostname (una sola etiqueta vale: intranet/localhost).
  final finHost = d.indexOf(RegExp(r'[/?#]'));
  final host = finHost < 0 ? d : d.substring(0, finHost);
  if (!_hostCanonico(host)) {
    return _invalido('tag d debe empezar por el hostname '
        'canónico de la URI (https implícito)');
  }
  return null;
}

/// Tag único opcional `["nombre", valor]`; devuelve el
/// valor o null dejando el motivo en [motivo].
({String? valor, String? motivo}) _unico(Evento evento, String nombre) {
  final tags = _tags(evento, nombre);
  if (tags.isEmpty) return (valor: null, motivo: null);
  if (tags.length > 1 ||
      tags.single.length != 2 ||
      tags.single[1].trim().isEmpty ||
      _control.hasMatch(tags.single[1])) {
    return (
      valor: null,
      motivo: _invalido('tag $nombre debe ser único y '
          'no vacío')
    );
  }
  return (valor: tags.single[1], motivo: null);
}

/// null si no es marcador o si está bien formado.
///
/// Returns null when the event is not a web bookmark or
/// when it is well formed; otherwise the rejection
/// reason. Only kind 39701 is checked.
String? motivoMarcadorWebInvalido(Evento evento) {
  if (evento.kind != 39701) return null;

  final ds = _tags(evento, 'd');
  if (ds.length != 1 || ds.single.length != 2) {
    return _invalido('marcador kind 39701 exige '
        'exactamente un tag d con la URI');
  }
  final motivoD = _motivoD(ds.single[1]);
  if (motivoD != null) return motivoD;

  final titulo = _unico(evento, 'title');
  if (titulo.motivo != null) return titulo.motivo;

  final publicado = _unico(evento, 'published_at');
  if (publicado.motivo != null) return publicado.motivo;
  if (publicado.valor != null) {
    final valor = publicado.valor!;
    final cuando = _digitos.hasMatch(valor) ? int.tryParse(valor) : null;
    if (cuando == null || cuando <= 0) {
      return _invalido('tag published_at debe ser el '
          'timestamp Unix en segundos de la primera '
          'publicación');
    }
    if (cuando > evento.createdAt) {
      return _invalido('tag published_at posterior al '
          'created_at del marcador');
    }
  }

  // Temas t sin repetir (la forma hashtag la valida
  // perfil.dart): un t repetido no aporta y ensucia el
  // índice #t.
  final temas = <String>{};
  for (final t in _tags(evento, 't')) {
    if (t.length >= 2 && !temas.add(t[1])) {
      return _invalido('tag t repetido ${t[1]}');
    }
  }
  return null;
}
