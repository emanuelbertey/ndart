/// NIP-73 identificadores de contenido externo, parte relay:
/// un tag `i` referencia un objeto de afuera (URL, libro,
/// podcast, lugar, transacción…) y un tag `k` declara su tipo,
/// para consultar por `#i` exacto o por `#k` de tipo. En
/// comentarios NIP-22 la raíz usa las mayúsculas `I`/`K` con
/// los mismos valores. El relay valida la forma normalizada
/// de la tabla de la spec y que cada `i` tenga su `k` (y que
/// ningún `k` de tipo quede huérfano o no coincida), guarda,
/// difunde y filtra por `#i`/`#k`/`#I`/`#K`.
///
/// No se toca el tag `i` de otros NIP: en kind 10011 es la
/// identidad externa NIP-39, en kind 1063 el infohash
/// NIP-94, en kind 2003 la referencia de catálogo NIP-35 y
/// en kinds 5000-7000 la entrada de trabajo NIP-90
/// (imdb:/tmdb:/tcat:…) y en kind 38383 el `k` es sell/buy de
/// la orden P2P NIP-69, no un tipo. En destacados kind 9802 la spec NIP-84 usa la
/// fuente `i` sin exigir `k`, así que ahí el `k` es opcional
/// pero si viene tiene que coincidir. Un `k` numérico es el
/// kind referenciado de otros NIP (25/18/22/89) y no es un
/// tipo NIP-73. Tipos fuera de la tabla de la spec se
/// rechazan, salvo blockchain, donde la cadena es libre.
library;

import 'evento.dart';

final _numerico = RegExp(r'^(0|[1-9]\d*)$');
final _isbn = RegExp(r'^isbn:(\d{9}[\dX]|\d{13})$');
final _geo = RegExp(r'^geo:[0-9bcdefghjkmnpqrstuvwxyz]{1,12}$');
final _osm = RegExp(r'^osm:(node|way|relation):[1-9]\d*$');
final _iso3166 = RegExp(r'^iso3166:[A-Z]{2}(-[A-Z0-9]{1,3})?$');
final _isan =
    RegExp(r'^isan:[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]$');
final _doi = RegExp(r'^doi:10\.\d{4,9}/\S+$');
final _hashtag = RegExp(r'^#[a-z0-9_][a-z0-9_-]*$');
final _podcast =
    RegExp(r'^podcast:(item:|publisher:)?guid:[A-Za-z0-9][A-Za-z0-9._-]*$');
final _blockchain = RegExp(r'^([a-z][a-z0-9-]*):(?:\d+:)?(tx|address):(\S+)$');
final _hexMinuscula = RegExp(r'^(0x)?[0-9a-f]+$');
final _direccion = RegExp(r'^[A-Za-z0-9]+$');

bool _urlWeb(String valor, {required bool normalizada}) {
  final uri = Uri.tryParse(valor);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      valor.contains(RegExp(r'\s'))) {
    return false;
  }
  if (!normalizada) return true;
  // Normalizada: sin fragmento y esquema/host en minúscula,
  // para que la misma página no se parta en dos #i.
  return uri.fragment.isEmpty &&
      !valor.contains('#') &&
      valor.startsWith('${uri.scheme}://${uri.host}');
}

/// Tipo NIP-73 que declara el valor de un tag `i`, o null si
/// no es un identificador de la tabla de la spec bien formado.
String? tipoContenidoExterno(String valor) {
  if (valor.isEmpty || valor.trim() != valor) return null;
  if (valor.startsWith('http://') || valor.startsWith('https://')) {
    return _urlWeb(valor, normalizada: true) ? 'web' : null;
  }
  if (_hashtag.hasMatch(valor)) return '#';
  if (_isbn.hasMatch(valor)) return 'isbn';
  if (_geo.hasMatch(valor)) return 'geo';
  if (_osm.hasMatch(valor)) return 'osm';
  if (_iso3166.hasMatch(valor)) return 'iso3166';
  if (_isan.hasMatch(valor)) return 'isan';
  if (_doi.hasMatch(valor) && valor == valor.toLowerCase()) return 'doi';
  final podcast = _podcast.firstMatch(valor);
  if (podcast != null) {
    return 'podcast:${podcast.group(1) ?? ''}guid';
  }
  final cadena = _blockchain.firstMatch(valor);
  if (cadena != null) {
    final resto = cadena.group(3)!;
    if (cadena.group(2) == 'tx') {
      // txid en hex minúscula (con 0x en EVM, sin él en bitcoin).
      return _hexMinuscula.hasMatch(resto) ? '${cadena.group(1)}:tx' : null;
    }
    // Dirección: base58/bech32/hex según cadena; si lleva 0x
    // es hex y va en minúscula, como pide la spec para EVM.
    final ok = resto.startsWith('0x')
        ? _hexMinuscula.hasMatch(resto)
        : _direccion.hasMatch(resto);
    return ok ? '${cadena.group(1)}:address' : null;
  }
  return null;
}

/// Valida un par de letras (`i`/`k` o raíz `I`/`K` de NIP-22).
String? _par(Evento evento, String letraI, String letraK,
    {required bool exigeK}) {
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-73)';

  final ies = tags(letraI);
  final kas = tags(letraK);
  final tipos = <String>{};
  final vistos = <String>{};
  for (final tag in ies) {
    if (tag.length < 2 || tag.length > 3) {
      return invalido('tag $letraI debe ser ["$letraI", <id>] con '
          'hint http(s) opcional');
    }
    final tipo = tipoContenidoExterno(tag[1]);
    if (tipo == null) {
      return invalido('tag $letraI "${tag[1]}" no es un '
          'identificador externo normalizado de la tabla NIP-73 '
          '(web/isbn/geo/osm/iso3166/isan/doi/#/podcast/blockchain)');
    }
    if (tag.length == 3 && !_urlWeb(tag[2], normalizada: false)) {
      return invalido('hint del tag $letraI debe ser URL http(s)');
    }
    if (!vistos.add(tag[1])) {
      return invalido('tag $letraI repetido: ${tag[1]}');
    }
    tipos.add(tipo);
  }

  final declarados = <String>{};
  for (final tag in kas) {
    if (tag.length != 2 || tag[1].isEmpty) {
      return invalido('tag $letraK debe ser ["$letraK", <tipo>]');
    }
    // k/K numérico: kind referenciado de otro NIP, no tipo 73.
    if (_numerico.hasMatch(tag[1])) continue;
    if (!declarados.add(tag[1])) {
      return invalido('tag $letraK repetido: ${tag[1]}');
    }
    if (!tipos.contains(tag[1])) {
      return invalido('tag $letraK "${tag[1]}" sin tag $letraI '
          'de ese tipo');
    }
  }
  if (exigeK) {
    for (final tipo in tipos) {
      if (!declarados.contains(tipo)) {
        return invalido('falta tag $letraK "$tipo" para el '
            'identificador externo $letraI');
      }
    }
  }
  return null;
}

/// null si el evento no trae `i`/`I` NIP-73 o está bien
/// formado; motivo de rechazo si no.
String? motivoContenidoExternoInvalido(Evento evento) {
  // i con otro significado: identidad NIP-39 / infohash
  // NIP-94 / catálogo NIP-35 / entrada DVM NIP-90 / id de
  // app en release y asset NIP-82.
  // 30385: el sujeto va en el d y el k es su tipo NIP-73,
  // sin tag i compañero; lo valida aserciones.dart (NIP-85).
  if (evento.kind == 10011 ||
      evento.kind == 1063 ||
      evento.kind == 2003 ||
      evento.kind == 30385 ||
      evento.kind == 38383 ||
      evento.kind == 30063 ||
      evento.kind == 3063 ||
      evento.kind == 30166 ||
      (evento.kind >= 5000 && evento.kind <= 7000)) {
    return null;
  }
  // Sin i/I/k/K no hay par que validar (ver Evento.nombresTags).
  final nombres = evento.nombresTags;
  if (!nombres.contains('i') &&
      !nombres.contains('I') &&
      !nombres.contains('k') &&
      !nombres.contains('K')) {
    return null;
  }
  // NIP-84: fuente i sin k obligatorio en destacado 9802.
  final minusculas = _par(evento, 'i', 'k', exigeK: evento.kind != 9802);
  if (minusculas != null) return minusculas;
  return _par(evento, 'I', 'K', exigeK: true);
}
