/// NIP-18 Reposts, parte relay: kind 6 repostea una nota kind 1 y
/// kind 16 es el repost genérico de cualquier otro kind. Ambos
/// llevan tag `e` con el id reposteado (y URL de relay como tercer
/// elemento), `p` con el autor original y, en el genérico, `k` con
/// el kind reposteado y `a` con la coordenada si es
/// reemplazable/direccionable. El `content` es el JSON stringificado
/// del evento reposteado (puede ir vacío en kind 6; en kind 16 de un
/// reemplazable sin tag `a` es obligatorio, porque si no no hay forma
/// de saber qué versión se reposteó).
///
/// El relay valida la forma y, si hay JSON embebido, que sea un
/// evento real (id y firma Schnorr verifican) y que coincida con los
/// tags `e`/`p`/`k`: un repost no puede embeber un evento distinto
/// del que declara, ni un kind 6 embeber algo que no sea kind 1, ni
/// un kind 16 embeber un kind 1 (para eso está el 6). También valida
/// los tags `q` de quote repost en cualquier evento: id hex64 o
/// coordenada `kind:pubkey:d`, hint de relay ws(s) y pubkey hex64.
/// Lo válido se guarda/difunde y se filtra por `#e`/`#p`/`#k`/`#a`/`#q`.
///
/// NIP-18 Reposts, relay side: kind 6 reposts a kind 1 note and
/// kind 16 is the generic repost of any other kind. Both carry
/// an `e` tag with the reposted id (and a relay URL as third
/// element), a `p` tag with the original author and, in the
/// generic one, a `k` tag with the reposted kind and an `a` tag
/// with the coordinate when it is replaceable/addressable. The
/// `content` is the stringified JSON of the reposted event (it
/// may be empty in kind 6; in kind 16 of a replaceable event
/// without an `a` tag it is required, since otherwise there is
/// no way to know which version was reposted).
///
/// The relay validates the shape and, when there is embedded
/// JSON, that it is a real event (id and Schnorr signature
/// verify) matching the `e`/`p`/`k` tags: a repost cannot embed
/// an event other than the one it declares, nor can a kind 6
/// embed something that is not kind 1, nor a kind 16 embed a
/// kind 1 (that is what kind 6 is for). It also validates the
/// `q` quote-repost tags on any event: hex64 id or
/// `kind:pubkey:d` coordinate, ws(s) relay hint and hex64
/// pubkey. Valid reposts are stored, broadcast and filtered by
/// `#e`/`#p`/`#k`/`#a`/`#q`.
library;


import 'evento.dart';
import 'limites.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

bool _esUrlRelay(String s) => s.startsWith('ws://') || s.startsWith('wss://');

/// null si los tags `q` están bien formados; motivo si no. Aplica a
/// cualquier kind (quote repost), no solo a 6/16.
String? _motivoQMalo(Evento evento) {
  // Sin tag q no hay nada que validar: no escanear los tags
  // de cada EVENT (ver Evento.nombresTags).
  if (!evento.tieneTag('q')) return null;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'q') continue;
    if (t.length < 2 ||
        (!_hex64.hasMatch(t[1]) && !_coordenada.hasMatch(t[1]))) {
      return 'invalid: tag q debe ser id hex64 o coordenada '
          'kind:pubkey:d (NIP-18)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_esUrlRelay(t[2])) {
      return 'invalid: hint de relay del tag q no es ws(s):// (NIP-18)';
    }
    if (t.length >= 4 && t[3].isNotEmpty && !_hex64.hasMatch(t[3])) {
      return 'invalid: pubkey del tag q no es hex64 (NIP-18)';
    }
  }
  return null;
}

/// null si no es repost ni trae `q`, o si está bien formado.
///
/// Why [evento] is a malformed NIP-18 repost, or null when it
/// is well formed or not a repost at all. Any `q` quote-repost
/// tag must hold a hex64 id or a `kind:pubkey:d` coordinate,
/// with a ws(s) relay hint and a hex64 pubkey when present.
/// A kind 6 or 16 repost needs an `e` tag with the reposted
/// hex64 id (a relay URL in it must be ws(s)), hex64 `p` tags,
/// and consistent `k` tags: kind 6 only reposts kind 1 and
/// kind 16 never does. An `a` coordinate must agree with the
/// declared `k` and `p`. Empty `content` is fine except for a
/// kind 16 repost of a replaceable event without an `a` tag,
/// which must embed the full JSON; embedded JSON must be the
/// declared event itself, with a verifying id and signature.
String? motivoRepostInvalido(Evento evento) {
  final motivoQ = _motivoQMalo(evento);
  if (motivoQ != null) return motivoQ;
  if (evento.kind != 6 && evento.kind != 16) return null;

  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  // e obligatorio: el id reposteado, hex64, con URL de relay como
  // tercer elemento (la spec lo pide MUST; se acepta vacío/ausente
  // porque clientes reales lo omiten, pero si viene tiene que ser
  // una URL ws(s) de verdad, no cualquier texto).
  final es = tags('e');
  if (es.isEmpty) {
    return 'invalid: repost kind ${evento.kind} sin tag e (NIP-18)';
  }
  for (final t in es) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag e de repost no es id hex64 (NIP-18)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_esUrlRelay(t[2])) {
      return 'invalid: URL de relay del tag e no es ws(s):// (NIP-18)';
    }
  }
  final idReposteado = es.first[1];

  final ps = tags('p');
  for (final t in ps) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag p de repost no es pubkey hex64 (NIP-18)';
    }
  }

  // k: kind reposteado. En kind 6, si viene, tiene que ser 1; en
  // kind 16 es el que dice qué se repostea y no puede ser 1.
  int? kindReposteado;
  for (final t in tags('k')) {
    final k = t.length >= 2 ? int.tryParse(t[1]) : null;
    if (k == null || k < 0 || k > 65535) {
      return 'invalid: tag k de repost no es kind numérico (NIP-18)';
    }
    kindReposteado ??= k;
    if (k != kindReposteado) {
      return 'invalid: tags k de repost contradictorios (NIP-18)';
    }
  }
  if (evento.kind == 6 && kindReposteado != null && kindReposteado != 1) {
    return 'invalid: repost kind 6 es solo para kind 1, '
        'k=$kindReposteado va en kind 16 (NIP-18)';
  }
  if (evento.kind == 16 && kindReposteado == 1) {
    return 'invalid: repost genérico kind 16 no repostea kind 1, '
        'para eso está kind 6 (NIP-18)';
  }

  // a: coordenada del reemplazable/direccionable reposteado; si
  // viene, su kind/pubkey tienen que coincidir con k/p declarados.
  final as = tags('a');
  for (final t in as) {
    final m = t.length >= 2 ? _coordenada.firstMatch(t[1]) : null;
    if (m == null) {
      return 'invalid: tag a de repost no es coordenada '
          'kind:pubkey:d (NIP-18)';
    }
    final kindA = int.parse(m.group(1)!);
    if (kindReposteado != null && kindA != kindReposteado) {
      return 'invalid: tag a (kind $kindA) no coincide con '
          'k=$kindReposteado (NIP-18)';
    }
    if (ps.isNotEmpty && m.group(2) != ps.first[1]) {
      return 'invalid: tag a no coincide con el autor del tag p '
          '(NIP-18)';
    }
  }

  // Content: vacío vale en kind 6 y en kind 16 con tag a. En kind 16
  // de un reemplazable/direccionable sin a, la spec exige el JSON
  // completo de la versión reposteada.
  final contenido = evento.content.trim();
  final esReemplazable = kindReposteado != null &&
      (kindReposteado == 0 ||
          kindReposteado == 3 ||
          (kindReposteado >= 10000 && kindReposteado < 40000));
  if (contenido.isEmpty) {
    if (evento.kind == 16 && esReemplazable && as.isEmpty) {
      return 'invalid: repost kind 16 de reemplazable sin tag a '
          'debe embeber el JSON completo (NIP-18)';
    }
    return null;
  }

  // JSON embebido: tiene que ser el evento declarado, firmado de
  // verdad. Si no verifica o no coincide, es un repost trucho.
  dynamic crudo;
  try {
    crudo = jsonDecodeAcotado(contenido);
  } catch (_) {
    return 'invalid: content de repost no es JSON del evento '
        'reposteado ni vacío (NIP-18)';
  }
  final embebido = Evento.desdeJson(crudo);
  if (embebido == null) {
    return 'invalid: content de repost no es un evento válido '
        '(NIP-18)';
  }
  final motivoEmbebido = embebido.validar();
  if (motivoEmbebido != null) {
    return 'invalid: evento embebido en el repost no verifica: '
        '$motivoEmbebido (NIP-18)';
  }
  if (embebido.id != idReposteado) {
    return 'invalid: evento embebido no es el del tag e (NIP-18)';
  }
  if (evento.kind == 6 && embebido.kind != 1) {
    return 'invalid: repost kind 6 embebe kind ${embebido.kind}, '
        'solo kind 1 (NIP-18)';
  }
  if (evento.kind == 16 && embebido.kind == 1) {
    return 'invalid: repost genérico kind 16 embebe kind 1, '
        'para eso está kind 6 (NIP-18)';
  }
  if (kindReposteado != null && embebido.kind != kindReposteado) {
    return 'invalid: evento embebido kind ${embebido.kind} no '
        'coincide con k=$kindReposteado (NIP-18)';
  }
  if (ps.isNotEmpty && embebido.pubkey != ps.first[1]) {
    return 'invalid: evento embebido no es del autor del tag p '
        '(NIP-18)';
  }
  return null;
}
