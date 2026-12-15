/// NIP-58 Insignias (badges), parte relay: definición
/// direccionable kind 30009 del emisor (`d` único, `name`/
/// `description`/`image`/`thumb` opcionales con URL y
/// dimensiones `anchoxalto`), premio kind 8 (un solo tag `a` a
/// la definición 30009 y uno o más `p` premiados) y exhibición
/// en perfil kind 10008 / set kind 30008 (pares ordenados y
/// consecutivos `a` definición + `e` premio; en 10008 también
/// puede ir un `a` suelto a un set 30008). El `d` del set y la
/// forma de lista NIP-51 los valida listas.dart; acá va lo
/// propio de insignias. El premio solo lo firma el emisor de
/// la definición (la pubkey de la coordenada `a` tiene que
/// ser el autor del kind 8): si no, cualquiera premiaría con
/// la insignia ajena. No se exige que definición/premio estén
/// guardados en este relay: pueden vivir en otro.
///
/// NIP-58 badges, relay side: the issuer's addressable
/// definition kind 30009 (unique `d`, optional
/// `name`/`description`/`image`/`thumb` with a URL and
/// `widthxheight` dimensions), the award kind 8 (exactly one
/// `a` tag pointing at the 30009 definition and one or more
/// awarded `p` tags), and profile display kind 10008 / set
/// kind 30008 (ordered, consecutive `a` definition + `e` award
/// pairs; in 10008 a lone `a` may also reference a whole 30008
/// set). The set's `d` and the NIP-51 list shape are validated
/// by listas.dart; this file covers what is specific to
/// badges. Only the definition's issuer may sign the award
/// (the pubkey in the `a` coordinate must be the kind 8
/// author): otherwise anyone could award someone else's
/// badge. The definition and award do not need to be stored
/// on this relay: they may live on another one.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _dimensiones = RegExp(r'^[1-9]\d*x[1-9]\d*$');

bool _esUrlHttp(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

bool _hintValido(List<String> tag) {
  if (tag.length < 3 || tag[2].isEmpty) return true;
  final uri = Uri.tryParse(tag[2]);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Coordenada `kind:pubkey:d` parseada, o null si no es válida
/// (el `d` puede contener ':'; acá además tiene que ser no vacío).
///
/// Parsed `kind:pubkey:d` coordinate, or null if it is not
/// valid (the `d` may contain ':'; here it must also be
/// non-empty).
({int kind, String pubkey, String d})? _coordenada(String valor) {
  final i1 = valor.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = valor.indexOf(':', i1 + 1);
  if (i2 < 0) return null;
  final kind = int.tryParse(valor.substring(0, i1));
  final pubkey = valor.substring(i1 + 1, i2);
  final d = valor.substring(i2 + 1);
  if (kind == null || !_hex64.hasMatch(pubkey) || d.isEmpty) return null;
  return (kind: kind, pubkey: pubkey, d: d);
}

/// null si está bien formado (o no es de insignias); motivo si no.
///
/// Null if the event is well formed (or is not a badge event);
/// otherwise the rejection reason. Covers the definition
/// (kind 30009: exactly one non-empty `d`, no duplicated
/// `name`/`description`/`image`, http(s) image and thumb URLs
/// with optional `widthxheight` dimensions), the award
/// (kind 8: exactly one `a` to a 30009 definition signed by
/// the same issuer, at least one distinct awarded `p`, ws(s)
/// relay hints) and profile display / sets (kinds 10008 and
/// 30008: consecutive `a` definition + `e` award pairs with
/// no repeats; only 10008 may carry a lone `a` to a 30008
/// set). Any other kind returns null.
String? motivoInsigniaInvalida(Evento evento) {
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  switch (evento.kind) {
    case 30009:
      final ds = tags('d');
      if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
        return 'invalid: definición de insignia kind 30009 exige '
            'exactamente un tag d no vacío (NIP-58)';
      }
      for (final nombre in ['name', 'description']) {
        final encontrados = tags(nombre);
        if (encontrados.length > 1) {
          return 'invalid: tag $nombre duplicado en definición '
              'de insignia (NIP-58)';
        }
        if (encontrados.isNotEmpty &&
            (encontrados.single.length < 2 ||
                encontrados.single[1].trim().isEmpty)) {
          return 'invalid: tag $nombre vacío en definición de '
              'insignia (NIP-58)';
        }
      }
      final imagenes = tags('image');
      if (imagenes.length > 1) {
        return 'invalid: tag image duplicado en definición de '
            'insignia (NIP-58)';
      }
      for (final tag in [...imagenes, ...tags('thumb')]) {
        if (tag.length < 2 || !_esUrlHttp(tag[1])) {
          return 'invalid: tag ${tag[0]} de insignia no es URL '
              'http(s) (NIP-58)';
        }
        if (tag.length >= 3 &&
            tag[2].isNotEmpty &&
            !_dimensiones.hasMatch(tag[2])) {
          return 'invalid: dimensiones de ${tag[0]} de insignia '
              'deben ser anchoxalto (NIP-58)';
        }
      }
      return null;

    case 8:
      final as = tags('a');
      if (as.length != 1 || as.single.length < 2) {
        return 'invalid: premio kind 8 exige exactamente un tag '
            'a a la definición (NIP-58)';
      }
      final coord = _coordenada(as.single[1]);
      if (coord == null || coord.kind != 30009) {
        return 'invalid: tag a del premio no es coordenada '
            '30009:emisor:d (NIP-58)';
      }
      if (coord.pubkey != evento.pubkey) {
        return 'invalid: el premio kind 8 solo lo firma el '
            'emisor de la definición (NIP-58)';
      }
      if (!_hintValido(as.single)) {
        return 'invalid: relay hint del tag a del premio no es '
            'ws(s) (NIP-58)';
      }
      final premiados = tags('p');
      if (premiados.isEmpty) {
        return 'invalid: premio kind 8 sin tag p de premiado '
            '(NIP-58)';
      }
      final vistos = <String>{};
      for (final tag in premiados) {
        if (tag.length < 2 || !_hex64.hasMatch(tag[1])) {
          return 'invalid: premiado p del kind 8 no es pubkey '
              'hex64 (NIP-58)';
        }
        if (!vistos.add(tag[1])) {
          return 'invalid: premiado p repetido en premio kind 8 '
              '(NIP-58)';
        }
        if (!_hintValido(tag)) {
          return 'invalid: relay hint del tag p del premio no '
              'es ws(s) (NIP-58)';
        }
      }
      return null;

    case 10008:
    case 30008:
      // Pares ordenados a(30009)+e(premio) consecutivos entre
      // los tags a/e; en el perfil 10008 un a(30008) suelto
      // referencia un set entero. Un a/e huérfano la spec dice
      // que el cliente lo ignore: acá se rechaza, como el
      // resto de formas inválidas que este relay no guarda.
      // Ordered, consecutive a(30009)+e(award) pairs among the
      // a/e tags; in profile 10008 a lone a(30008) references
      // a whole set. The spec says clients should ignore an
      // orphan a/e: here it is rejected, like every other
      // invalid shape this relay does not store.
      final pares = [
        for (final t in evento.tags)
          if (t.isNotEmpty && (t[0] == 'a' || t[0] == 'e')) t
      ];
      final definiciones = <String>{};
      final premios = <String>{};
      var i = 0;
      while (i < pares.length) {
        final tag = pares[i];
        if (tag[0] == 'e') {
          return 'invalid: tag e sin su a de definición antes '
              'en insignias kind ${evento.kind} (NIP-58)';
        }
        final coord = tag.length >= 2 ? _coordenada(tag[1]) : null;
        if (coord == null ||
            (coord.kind != 30009 &&
                !(evento.kind == 10008 && coord.kind == 30008))) {
          return 'invalid: tag a de insignias kind '
              '${evento.kind} no es coordenada 30009'
              '${evento.kind == 10008 ? ' ni 30008' : ''} (NIP-58)';
        }
        if (!_hintValido(tag)) {
          return 'invalid: relay hint del tag a de insignias '
              'no es ws(s) (NIP-58)';
        }
        if (!definiciones.add(tag[1])) {
          return 'invalid: insignia repetida en kind '
              '${evento.kind} (NIP-58)';
        }
        if (coord.kind == 30008) {
          i++; // set referenciado entero, sin e que lo siga
          continue;
        }
        if (i + 1 >= pares.length || pares[i + 1][0] != 'e') {
          return 'invalid: tag a de definición sin su e de '
              'premio en insignias kind ${evento.kind} (NIP-58)';
        }
        final premio = pares[i + 1];
        if (premio.length < 2 || !_hex64.hasMatch(premio[1])) {
          return 'invalid: tag e de premio no es id hex64 en '
              'insignias kind ${evento.kind} (NIP-58)';
        }
        if (!_hintValido(premio)) {
          return 'invalid: relay hint del tag e de premio no '
              'es ws(s) (NIP-58)';
        }
        if (!premios.add(premio[1])) {
          return 'invalid: premio e repetido en insignias kind '
              '${evento.kind} (NIP-58)';
        }
        i += 2;
      }
      return null;

    default:
      return null;
  }
}
