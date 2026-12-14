/// NIP-72, parte relay: comunidades moderadas (estilo
/// Reddit). La definición es el direccionable kind 34550
/// (`d` identidad, `name`/`description`/`image`/`rules`,
/// moderadores en tags `p` con marca `moderator`, relays
/// preferidos en tags `relay` con marca opcional
/// `author`/`requests`/`approvals`) y la aprobación de un
/// post es el kind 4550. El post en sí hoy es un comentario
/// NIP-22 kind 1111 con raíz `A`/`K=34550` (ya lo valida
/// `comentario.dart`); el kind 1 con tag `a` a la comunidad
/// es compatibilidad vieja y entra como nota común.
///
/// La aprobación MUST traer uno o más `a` de comunidad
/// (`34550:<pubkey>:<d>`), un `e` o un `a` no-comunidad que
/// apunte al post, y el `p` de su autor; SHOULD traer el
/// post embebido en `content` y un `k` con su kind. Con
/// tag `e` el embebido es MUST (el relay borra versiones
/// viejas de un reemplazable y el cliente tiene que poder
/// ver la versión aprobada), así que acá se exige y se
/// cruza todo: el embebido verifica firma (como en el
/// repost NIP-18), su id es el del `e`, su autor el del
/// `p`, su kind el del `k` y, si hay `a` de post, su
/// coordenada es esa. Sin `e` (solo `a`: el moderador
/// autoriza cambios futuros sin reaprobbar) el `content`
/// puede ir vacío; si viene, se cruza igual.
///
/// Cualquiera puede aprobar: la spec dice que el cliente
/// decide qué aprobaciones honra (SHOULD al menos las de
/// los moderadores definidos), así que el relay NO filtra
/// por moderador — guardar solo aprobaciones de la lista
/// actual rompería la rotación de moderadores y las
/// copias re-firmadas que la propia spec recomienda. Una
/// aprobación tampoco puede embeber un evento protegido
/// (tag `-`, NIP-70): sería republicarlo de contrabando,
/// igual que en un repost. La definición se guarda con
/// reemplazo por autor+`d` (SQLite) y todo se filtra por
/// `#a`/`#e`/`#p`/`#k`/`#d`. Tags desconocidos pasan.
library;

import 'dart:convert';

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _kindNumerico = RegExp(r'^(0|[1-9][0-9]*)$');
final _dimensiones = RegExp(r'^[1-9][0-9]*x[1-9][0-9]*$');
final _control = RegExp(r'[\x00-\x1f\x7f]');

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

bool _urlConHost(String valor, Set<String> esquemas) {
  if (_control.hasMatch(valor) || valor.contains(' ')) return false;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      esquemas.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Hint de relay en la posición 2 de un tag `a`/`e`/`p`:
/// ausente o vacío vale, si viene es URL ws(s).
bool _hintValido(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || _urlConHost(tag[2], {'ws', 'wss'});

/// Coordenada `kind:pubkey:d` ya partida; el `d` puede
/// traer `:` adentro. null si no tiene esa forma.
({int kind, String pubkey, String d})? _coordenada(String valor) {
  final i1 = valor.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = valor.indexOf(':', i1 + 1);
  if (i2 < 0) return null;
  final kindTexto = valor.substring(0, i1);
  if (!_kindNumerico.hasMatch(kindTexto)) return null;
  final kind = int.parse(kindTexto);
  final pubkey = valor.substring(i1 + 1, i2);
  if (kind > 65535 || !_hex64.hasMatch(pubkey)) return null;
  return (kind: kind, pubkey: pubkey, d: valor.substring(i2 + 1));
}

String? _definicionInvalida(Evento evento) {
  final ds = _tags(evento, 'd');
  if (ds.length != 1 ||
      ds.single.length != 2 ||
      ds.single[1].isEmpty ||
      _control.hasMatch(ds.single[1])) {
    return 'invalid: comunidad kind 34550 debe tener un solo '
        'tag d no vacío (NIP-72)';
  }
  for (final nombre in ['name', 'description', 'rules']) {
    final tags = _tags(evento, nombre);
    if (tags.length > 1 ||
        (tags.isNotEmpty &&
            (tags.single.length != 2 || tags.single[1].isEmpty))) {
      return 'invalid: tag $nombre de comunidad debe ser único '
          'y no vacío (NIP-72)';
    }
  }
  final imagenes = _tags(evento, 'image');
  if (imagenes.length > 1) {
    return 'invalid: comunidad con más de un tag image (NIP-72)';
  }
  if (imagenes.isNotEmpty) {
    final imagen = imagenes.single;
    if (imagen.length < 2 ||
        imagen.length > 3 ||
        !_urlConHost(imagen[1], {'http', 'https'}) ||
        (imagen.length == 3 &&
            imagen[2].isNotEmpty &&
            !_dimensiones.hasMatch(imagen[2]))) {
      return 'invalid: tag image de comunidad debe ser '
          '["image", <url http(s)>, <ancho>x<alto> opcional] '
          '(NIP-72)';
    }
  }
  // Moderadores: p hex64 sin repetir, hint ws(s) y marca
  // moderator si viene cuarta posición.
  final moderadores = <String>{};
  for (final p in _tags(evento, 'p')) {
    if (p.length < 2 ||
        p.length > 4 ||
        !_hex64.hasMatch(p[1]) ||
        !_hintValido(p) ||
        (p.length == 4 && p[3].isNotEmpty && p[3] != 'moderator')) {
      return 'invalid: moderador de comunidad debe ser '
          '["p", <pubkey hex64>, <relay opcional>, "moderator"] '
          '(NIP-72)';
    }
    if (!moderadores.add(p[1])) {
      return 'invalid: moderador de comunidad repetido (NIP-72)';
    }
  }
  final relays = <String>{};
  for (final relay in _tags(evento, 'relay')) {
    if (relay.length < 2 ||
        relay.length > 3 ||
        !_urlConHost(relay[1], {'ws', 'wss'}) ||
        (relay.length == 3 &&
            relay[2].isNotEmpty &&
            !{'author', 'requests', 'approvals'}.contains(relay[2]))) {
      return 'invalid: tag relay de comunidad debe ser '
          '["relay", <url ws(s)>, author|requests|approvals '
          'opcional] (NIP-72)';
    }
    final marca = relay.length == 3 ? relay[2] : '';
    if (!relays.add('${relay[1]}|$marca')) {
      return 'invalid: tag relay de comunidad repetido (NIP-72)';
    }
  }
  return null;
}

String? _aprobacionInvalida(Evento evento) {
  // Tags a: los de comunidad empiezan con 34550:, el resto
  // apunta al post aprobado (a lo sumo uno).
  final comunidades = <String>{};
  ({int kind, String pubkey, String d})? postA;
  for (final a in _tags(evento, 'a')) {
    if (a.length < 2 || !_hintValido(a)) {
      return 'invalid: tag a de aprobación sin coordenada o '
          'con relay hint que no es ws(s) (NIP-72)';
    }
    final coord = _coordenada(a[1]);
    if (coord == null) {
      return 'invalid: tag a de aprobación no es coordenada '
          'kind:pubkey:d (NIP-72)';
    }
    if (coord.kind == 34550) {
      if (coord.d.isEmpty || _control.hasMatch(coord.d)) {
        return 'invalid: tag a de comunidad sin d en la '
            'coordenada 34550 (NIP-72)';
      }
      if (!comunidades.add(a[1])) {
        return 'invalid: aprobación con tag a de comunidad '
            'repetido (NIP-72)';
      }
    } else {
      if (postA != null) {
        return 'invalid: aprobación con más de un tag a de '
            'post (NIP-72)';
      }
      // Direccionable sin d no identifica nada; reemplazable
      // lleva d vacío por definición.
      if (coord.kind >= 30000 && coord.kind < 40000 && coord.d.isEmpty) {
        return 'invalid: tag a de post direccionable sin d '
            '(NIP-72)';
      }
      postA = coord;
    }
  }
  if (comunidades.isEmpty) {
    return 'invalid: aprobación kind 4550 sin tag a de '
        'comunidad 34550 (NIP-72)';
  }
  final es = _tags(evento, 'e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 ||
              !_hex64.hasMatch(es.single[1]) ||
              !_hintValido(es.single)))) {
    return 'invalid: aprobación debe tener a lo sumo un tag e '
        'con id hex64 y relay hint ws(s) (NIP-72)';
  }
  if (es.isEmpty && postA == null) {
    return 'invalid: aprobación kind 4550 sin tag e ni tag a '
        'del post aprobado (NIP-72)';
  }
  final ps = _tags(evento, 'p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      !_hex64.hasMatch(ps.single[1]) ||
      !_hintValido(ps.single)) {
    return 'invalid: aprobación debe tener un solo tag p con '
        'el autor del post, hex64 y relay hint ws(s) (NIP-72)';
  }
  final ks = _tags(evento, 'k');
  int? kindPost;
  if (ks.isNotEmpty) {
    if (ks.length != 1 ||
        ks.single.length != 2 ||
        !_kindNumerico.hasMatch(ks.single[1]) ||
        int.parse(ks.single[1]) > 65535) {
      return 'invalid: tag k de aprobación debe ser único y '
          'el kind numérico del post (NIP-72)';
    }
    kindPost = int.parse(ks.single[1]);
    if (postA != null && kindPost != postA.kind) {
      return 'invalid: tag k $kindPost no coincide con el '
          'kind ${postA.kind} del tag a del post (NIP-72)';
    }
  }

  // Post embebido: MUST con tag e, opcional sin él. Si
  // viene, verifica firma y coincide con e/a/p/k.
  final contenido = evento.content.trim();
  if (contenido.isEmpty) {
    if (es.isNotEmpty) {
      return 'invalid: aprobación con tag e debe embeber el '
          'post completo en content (NIP-72)';
    }
    return null;
  }
  dynamic crudo;
  try {
    crudo = jsonDecode(contenido);
  } catch (_) {
    return 'invalid: content de aprobación no es el JSON del '
        'post aprobado ni vacío (NIP-72)';
  }
  final embebido = Evento.desdeJson(crudo);
  if (embebido == null) {
    return 'invalid: content de aprobación no es un evento '
        'válido (NIP-72)';
  }
  if (embebido.tieneTag('-')) {
    return 'invalid: aprobación embebe un evento protegido '
        '(NIP-72/NIP-70)';
  }
  final motivoEmbebido = embebido.validar();
  if (motivoEmbebido != null) {
    return 'invalid: post embebido en la aprobación no '
        'verifica: $motivoEmbebido (NIP-72)';
  }
  if (es.isNotEmpty && embebido.id != es.single[1]) {
    return 'invalid: post embebido no es el del tag e (NIP-72)';
  }
  if (embebido.pubkey != ps.single[1]) {
    return 'invalid: post embebido no es del autor del tag p '
        '(NIP-72)';
  }
  if (kindPost != null && embebido.kind != kindPost) {
    return 'invalid: post embebido kind ${embebido.kind} no '
        'coincide con k=$kindPost (NIP-72)';
  }
  if (postA != null &&
      (embebido.kind != postA.kind ||
          embebido.pubkey != postA.pubkey ||
          embebido.identificadorD != postA.d)) {
    return 'invalid: post embebido no es el de la coordenada '
        'del tag a (NIP-72)';
  }
  return null;
}

/// null si no es comunidad/aprobación o si está bien
/// formado según NIP-72.
String? motivoComunidadInvalida(Evento evento) {
  if (evento.kind == 34550) return _definicionInvalida(evento);
  if (evento.kind == 4550) return _aprobacionInvalida(evento);
  return null;
}
