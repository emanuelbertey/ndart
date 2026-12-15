/// NIP-CC geocaching, parte relay: el dueño publica el
/// tesoro direccionable kind 37516 (`d`, `name`, geohashes
/// `g` de 3 a 9 caracteres en cadena de prefijos para
/// buscar por proximidad —se filtra por `#g`—, dificultad
/// `D` y terreno `T` de 1 a 5, tamaño `S`, tipo `t`
/// opcional —los tipos los definen los clientes, el relay
/// solo exige token en minúsculas sin repetir, y
/// `archived` convive con el tipo al retirar—, modificadores
/// `n`, `hint`, `mission` única, `image` http(s), relays
/// preferidos `r` ws(s) y clave pública `verification`
/// para probar presencia física), quien lo encuentra deja
/// el log kind 7516 (un `a` al tesoro, `image` opcionales
/// y, si es verificado, el evento 7517 embebido en el tag
/// `verification`), la prueba kind 7517 la firma la clave
/// de verificación escondida en el lugar (content exacto
/// `Geocache verification for <npub del finder>` y `a`
/// compuesto `<finder hex>:<naddr del tesoro>`), los logs
/// no-encontrado son comentarios NIP-22 kind 1111 sobre el
/// 37516 con `t` de log (`dnf`/`note`/`maintenance`, y
/// `archived` solo del dueño) y las colecciones
/// direccionables kind 37517 agrupan tesoros con `a`
/// ordenados (`d`/`title`, `g` de centro de 3 a 6,
/// `theme`/`map` de la spec).
///
/// El relay valida la forma y la coherencia que puede
/// comprobar sin descargar nada: el 7517 embebido en un
/// 7516 tiene que ser un evento firmado válido, nombrar
/// como finder al autor del log y apuntar con su `naddr`
/// al mismo tesoro del `a` del log; que la firma sea de
/// la clave `verification` declarada en el 37516 es del
/// cliente lector, que es quien cruza log contra ficha
/// (el relay no exige que la ficha esté guardada acá).
/// `first-to-find` exige `verification` en la ficha y el
/// tag `F` con el ganador solo vale con ese modificador;
/// modificadores `n` desconocidos pasan (compatibilidad
/// hacia adelante, la spec manda ignorarlos) y dos de la
/// misma categoría también (el cliente usa el primero).
/// La precisión mínima de geohash al publicar (8+, 9+
/// micro) es guía de cliente de la spec: la ficha de
/// ejemplo trae `g` desde 3 caracteres y entra igual.///
/// NIP-CC geocaching, relay side: the owner publishes the
/// addressable treasure kind 37516 (`d`, `name`, geohash
/// `g` tags of 3 to 9 characters forming a prefix chain so
/// clients can search by proximity with `#g`, difficulty
/// `D` and terrain `T` from 1 to 5, size `S`, optional
/// type `t` — types are defined by clients, the relay only
/// requires a lowercase token with no repeats, and
/// `archived` coexists with the type when the cache is
/// retired — modifiers `n`, `hint`, a single `mission`,
/// http(s) `image`, preferred ws(s) relays `r`, and a
/// `verification` public key used to prove physical
/// presence). Whoever finds it leaves the kind 7516 log
/// (one `a` to the treasure, optional `image` tags and,
/// when verified, the kind 7517 event embedded in the
/// `verification` tag); the kind 7517 proof is signed by
/// the verification key hidden at the spot (exact content
/// `Geocache verification for npub-of-the-finder` and a
/// composite `a` of `finder-hex:naddr-of-the-treasure`).
/// Did-not-find logs are NIP-22 kind 1111 comments on the
/// 37516 with a log `t` (`dnf`/`note`/`maintenance`, and
/// `archived` only from the owner), and the addressable
/// kind 37517 collections group treasures with ordered
/// `a` tags (`d`/`title`, a center `g` of 3 to 6
/// characters, and the spec's `theme`/`map`).
///
/// The relay validates the shape and the coherence it can
/// check without downloading anything: the 7517 embedded
/// in a 7516 must be a validly signed event, must name
/// the log's author as the finder, and its `naddr` must
/// point at the same treasure as the log's `a`; whether
/// the signature comes from the `verification` key
/// declared in the 37516 is for the reading client, which
/// is the one crossing the log against the listing (the
/// relay does not require the listing to be stored here).
/// `first-to-find` requires `verification` in the listing
/// and the winner tag `F` is only valid with that
/// modifier; unknown `n` modifiers pass (forward
/// compatibility, the spec says to ignore them) and so do
/// two of the same category (the client uses the first).
/// The minimum geohash precision when publishing (8+, 9+
/// for micro) is client guidance in the spec: the example
/// listing carries `g` from 3 characters and is accepted
/// all the same.
library;


import 'evento.dart';
import 'nip19.dart';
import 'limites.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _sinBlancos = RegExp(r'^\S+$');
const _tamanios = {'micro', 'small', 'regular', 'large', 'other'};
const _temas = {'adventure', 'mojave'};
const _mapas = {'original', 'dark', 'satellite', 'adventure'};
const _logsComentario = {'dnf', 'note', 'maintenance', 'archived'};

bool _urlValida(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      esquemas.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      !valor.contains(RegExp(r'\s'));
}

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

String _invalido(String detalle) => 'invalid: $detalle (NIP-CC)';

/// Coordenada de tesoro `37516:<pubkey>:<d>` (37515 es el
/// kind anterior que la spec sigue aceptando en las
/// colecciones 37517); devuelve (kind, autor, d) o null.
(int, String, String)? _coordenadaTesoro(String valor) {
  final partes = valor.split(':');
  if (partes.length < 3) return null;
  final kind = int.tryParse(partes[0]);
  if ((kind != 37516 && kind != 37515) || !_hex64.hasMatch(partes[1])) {
    return null;
  }
  final d = partes.sublist(2).join(':');
  if (d.isEmpty) return null;
  return (kind!, partes[1], d);
}

/// Tag único obligatorio u opcional de texto no vacío y
/// sin elementos de más; motivo si no.
String? _unicoTexto(Evento evento, String nombre, String que,
    {required bool obligatorio}) {
  final encontrados = _tags(evento, nombre);
  if (encontrados.isEmpty) {
    return obligatorio ? _invalido('$que exige un tag $nombre') : null;
  }
  if (encontrados.length != 1 ||
      encontrados.single.length != 2 ||
      encontrados.single[1].trim().isEmpty) {
    return _invalido('$que exige a lo sumo un tag $nombre no vacío');
  }
  return null;
}

/// Geohashes `g` en cadena de prefijos: cada uno es
/// prefijo del más largo, sin repetir, largos entre
/// [minimo] y [maximo]. Sin `g` solo si no es obligatorio.
String? _geohashes(Evento evento, String que,
    {required bool obligatorio, required int minimo, required int maximo}) {
  final valores = <String>{};
  for (final tag in _tags(evento, 'g')) {
    if (tag.length != 2 ||
        tag[1].length < minimo ||
        tag[1].length > maximo ||
        !_geohash.hasMatch(tag[1])) {
      return _invalido('tag g de $que debe ser geohash de $minimo a $maximo '
          'caracteres');
    }
    if (!valores.add(tag[1])) {
      return _invalido('tag g repetido en $que');
    }
  }
  if (valores.isEmpty) {
    return obligatorio ? _invalido('$que exige al menos un tag g') : null;
  }
  final masLargo = valores.reduce((a, b) => a.length >= b.length ? a : b);
  for (final valor in valores) {
    if (!masLargo.startsWith(valor)) {
      return _invalido(
          'tags g de $que deben ser prefijos del geohash más largo');
    }
  }
  return null;
}

/// URLs repetibles sin repetir (`image` http(s), `r` ws(s)).
String? _urls(Evento evento, String nombre, String que, Set<String> esquemas,
    String descripcion) {
  final vistos = <String>{};
  for (final tag in _tags(evento, nombre)) {
    if (tag.length != 2 || !_urlValida(tag[1], esquemas)) {
      return _invalido('tag $nombre de $que debe ser $descripcion');
    }
    if (!vistos.add(tag[1])) {
      return _invalido('tag $nombre repetido en $que');
    }
  }
  return null;
}

/// null si no es un evento NIP-CC o si está bien formado;
/// motivo de rechazo si no.
///
/// Why [evento] is not a well-formed NIP-CC event, or null
/// when it is not a NIP-CC event at all (kinds 37516,
/// 7516, 7517 and 37517, plus kind 1111 logs on a
/// treasure) or when it is well formed. The returned
/// reason is ready to send back in an `OK`/`CLOSED`
/// message.
String? motivoGeocachingInvalido(Evento evento) {
  switch (evento.kind) {
    case 37516:
      return _motivoTesoro(evento);
    case 7516:
      return _motivoLogEncontrado(evento);
    case 7517:
      return _motivoVerificacion(evento);
    case 37517:
      return _motivoColeccion(evento);
    case 1111:
      return _motivoLogComentario(evento);
    default:
      return null;
  }
}

String? _motivoTesoro(Evento evento) {
  const que = 'tesoro 37516';
  var motivo = _unicoTexto(evento, 'd', que, obligatorio: true) ??
      _unicoTexto(evento, 'name', que, obligatorio: true) ??
      _geohashes(evento, que, obligatorio: true, minimo: 3, maximo: 9);
  if (motivo != null) return motivo;
  for (final nombre in ['D', 'T']) {
    final encontrados = _tags(evento, nombre);
    if (encontrados.length != 1 ||
        encontrados.single.length != 2 ||
        !const {'1', '2', '3', '4', '5'}.contains(encontrados.single[1])) {
      return _invalido('$que exige un tag $nombre entero de 1 a 5');
    }
  }
  final tamanios = _tags(evento, 'S');
  if (tamanios.length != 1 ||
      tamanios.single.length != 2 ||
      !_tamanios.contains(tamanios.single[1])) {
    return _invalido('$que exige un tag S micro/small/regular/large/other');
  }
  // Tipo `t`: lo definen los clientes (traditional/multi/
  // mystery…), `archived` puede convivir al retirar; token
  // en minúsculas sin repetir, como el hashtag NIP-24.
  final tipos = <String>{};
  for (final tag in _tags(evento, 't')) {
    if (tag.length != 2 ||
        tag[1].isEmpty ||
        tag[1] != tag[1].toLowerCase() ||
        !_sinBlancos.hasMatch(tag[1])) {
      return _invalido('tag t de $que debe ser tipo en minúsculas '
          'sin blancos');
    }
    if (!tipos.add(tag[1])) return _invalido('tag t repetido en $que');
  }
  // Modificadores `n`: desconocidos pasan (la spec manda
  // ignorarlos) y dos de la misma categoría también (el
  // cliente usa el primero); solo forma de token.
  final modificadores = <String>{};
  for (final tag in _tags(evento, 'n')) {
    if (tag.length != 2 || !_sinBlancos.hasMatch(tag[1])) {
      return _invalido('tag n de $que debe ser un modificador sin blancos');
    }
    if (!modificadores.add(tag[1])) {
      return _invalido('modificador n repetido en $que');
    }
  }
  motivo = _unicoTexto(evento, 'hint', que, obligatorio: false) ??
      // `mission`: la spec prohíbe más de una (MUST NOT).
      _unicoTexto(evento, 'mission', que, obligatorio: false) ??
      _urls(evento, 'image', que, const {'http', 'https'}, 'URL http(s)') ??
      _urls(evento, 'r', que, const {'ws', 'wss'}, 'URL de relay ws(s)');
  if (motivo != null) return motivo;
  final verificacion = _tags(evento, 'verification');
  if (verificacion.length > 1 ||
      (verificacion.isNotEmpty &&
          (verificacion.single.length != 2 ||
              !_hex64.hasMatch(verificacion.single[1])))) {
    return _invalido(
        'tag verification de $que debe ser una pubkey hex64 única');
  }
  if (modificadores.contains('first-to-find') && verificacion.isEmpty) {
    return _invalido('tesoro 37516 first-to-find exige tag verification');
  }
  final ganadores = _tags(evento, 'F');
  if (ganadores.length > 1 ||
      (ganadores.isNotEmpty &&
          (ganadores.single.length != 2 ||
              !_hex64.hasMatch(ganadores.single[1])))) {
    return _invalido('tag F de $que debe ser una pubkey hex64 única');
  }
  if (ganadores.isNotEmpty && !modificadores.contains('first-to-find')) {
    return _invalido(
        'tag F de $que solo vale con el modificador first-to-find');
  }
  return null;
}

String? _motivoLogEncontrado(Evento evento) {
  const que = 'log encontrado 7516';
  final referencias = _tags(evento, 'a');
  if (referencias.length != 1 ||
      referencias.single.length < 2 ||
      referencias.single.length > 3) {
    return _invalido('$que exige un tag a al tesoro');
  }
  final coordenada = _coordenadaTesoro(referencias.single[1]);
  if (coordenada == null) {
    return _invalido('tag a de $que debe apuntar a 37516:<pubkey>:<d>');
  }
  if (referencias.single.length == 3 &&
      !_urlValida(referencias.single[2], const {'ws', 'wss'})) {
    return _invalido('hint de tag a en $que debe ser URL ws(s)');
  }
  final motivo =
      _urls(evento, 'image', que, const {'http', 'https'}, 'URL http(s)');
  if (motivo != null) return motivo;
  final pruebas = _tags(evento, 'verification');
  if (pruebas.isEmpty) return null;
  if (pruebas.length != 1 || pruebas.single.length != 2) {
    return _invalido('$que exige a lo sumo un tag verification');
  }
  // Prueba embebida: evento 7517 firmado válido, finder =
  // autor del log y naddr = el tesoro del `a`. Que la
  // firma sea de la clave declarada en la ficha lo cruza
  // el cliente lector contra el 37516.
  Object? crudo;
  try {
    crudo = jsonDecodeAcotado(pruebas.single[1]);
  } catch (_) {
    return _invalido('verification de $que no es JSON de evento 7517');
  }
  final embebido = Evento.desdeJson(crudo);
  if (embebido == null || embebido.kind != 7517) {
    return _invalido('verification de $que debe embebir un evento 7517');
  }
  if (embebido.validar() != null) {
    return _invalido('evento 7517 embebido en $que no verifica id/firma');
  }
  final motivoPrueba = _motivoVerificacion(embebido);
  if (motivoPrueba != null) return motivoPrueba;
  final (finder, destino) = _partesVerificacion(embebido)!;
  if (finder != evento.pubkey) {
    return _invalido('finder del 7517 embebido no es el autor del log 7516');
  }
  if (destino != coordenada) {
    return _invalido(
        'naddr del 7517 embebido no apunta al tesoro del log 7516');
  }
  return null;
}

/// (finder hex, coordenada del tesoro) de un 7517 ya
/// validado en forma, o null si el `a` compuesto no parsea.
(String, (int, String, String))? _partesVerificacion(Evento evento) {
  final referencias = _tags(evento, 'a');
  if (referencias.length != 1 || referencias.single.length != 2) {
    return null;
  }
  final valor = referencias.single[1];
  final corte = valor.indexOf(':');
  if (corte < 0) return null;
  final finder = valor.substring(0, corte);
  if (!_hex64.hasMatch(finder)) return null;
  Nip19 destino;
  try {
    destino = decodificarNip19(valor.substring(corte + 1));
  } catch (_) {
    return null;
  }
  if (destino.tipo != 'naddr' ||
      (destino.kind != 37516 && destino.kind != 37515) ||
      destino.autor == null ||
      destino.especial.isEmpty) {
    return null;
  }
  return (finder, (destino.kind!, destino.autor!, destino.especial));
}

String? _motivoVerificacion(Evento evento) {
  const que = 'verificación 7517';
  final partes = _partesVerificacion(evento);
  if (partes == null) {
    return _invalido(
        '$que exige un tag a <finder hex64>:<naddr de tesoro 37516>');
  }
  final esperado = 'Geocache verification for ${codificarNpub(partes.$1)}';
  if (evento.content != esperado) {
    return _invalido('content de $que debe ser "$esperado"');
  }
  return null;
}

String? _motivoColeccion(Evento evento) {
  const que = 'colección 37517';
  var motivo = _unicoTexto(evento, 'd', que, obligatorio: true) ??
      _unicoTexto(evento, 'title', que, obligatorio: true) ??
      _unicoTexto(evento, 'description', que, obligatorio: false) ??
      _urls(evento, 'image', que, const {'http', 'https'}, 'URL http(s)') ??
      _geohashes(evento, que, obligatorio: false, minimo: 3, maximo: 6);
  if (motivo != null) return motivo;
  for (final (nombre, valores) in [('theme', _temas), ('map', _mapas)]) {
    final encontrados = _tags(evento, nombre);
    if (encontrados.length > 1 ||
        (encontrados.isNotEmpty &&
            (encontrados.single.length != 2 ||
                !valores.contains(encontrados.single[1])))) {
      return _invalido(
          'tag $nombre de $que debe ser uno de ${valores.join('/')}');
    }
  }
  final referencias = _tags(evento, 'a');
  if (referencias.isEmpty) {
    return _invalido('$que exige al menos un tag a a un tesoro');
  }
  final vistos = <String>{};
  for (final tag in referencias) {
    if (tag.length < 2 || tag.length > 3 || _coordenadaTesoro(tag[1]) == null) {
      return _invalido('tag a de $que debe apuntar a 37516:<pubkey>:<d>');
    }
    if (tag.length == 3 && !_urlValida(tag[2], const {'ws', 'wss'})) {
      return _invalido('hint de tag a en $que debe ser URL ws(s)');
    }
    if (!vistos.add(tag[1])) {
      return _invalido('tesoro repetido en $que');
    }
  }
  return null;
}

/// Log comentario 1111 sobre un tesoro: la estructura
/// raíz/padre ya la valida NIP-22; acá solo el `t` de log
/// cuando la raíz `K` es el tesoro. Un 1111 sobre otra
/// cosa no es de NIP-CC y no se toca.
String? _motivoLogComentario(Evento evento) {
  final raices = _tags(evento, 'K');
  if (raices.length != 1 ||
      raices.single.length < 2 ||
      (raices.single[1] != '37516' && raices.single[1] != '37515')) {
    return null;
  }
  final tipos = _tags(evento, 't');
  if (tipos.isEmpty) return null; // sin t = nota general
  if (tipos.length != 1 ||
      tipos.single.length != 2 ||
      !_logsComentario.contains(tipos.single[1])) {
    return _invalido('log 1111 sobre tesoro exige un tag t '
        'dnf/note/maintenance/archived');
  }
  if (tipos.single[1] == 'archived') {
    // Retirar oficialmente es del dueño del tesoro (tag P,
    // ya cruzado contra la coordenada A por NIP-22).
    final duenios = _tags(evento, 'P');
    if (!duenios.any((t) => t.length >= 2 && t[1] == evento.pubkey)) {
      return _invalido('log archived sobre tesoro solo lo publica su dueño');
    }
  }
  return null;
}
