/// NIP-51 listas, parte relay: listas estándar reemplazables
/// (mute 10000, pinned 10001, bookmarks 10003, etc.) y sets
/// direccionables con `d` (follow sets 30000, relay sets 30002,
/// bookmark/curation/mute/emoji sets, starter packs 39089...).
/// Ítems públicos en tags, ítems privados cifrados NIP-44/NIP-04
/// en `content` (el relay no puede ni debe leerlos). El reemplazo
/// por autor+kind(+`d`) ya lo resuelve NIP-01/SQLite; acá solo se
/// valida la forma: ítems esperados por kind con valores sanos,
/// `d` único en sets (en 30007 el `d` es el kind silenciado) y
/// nada de ítems privados en texto plano en `content`.
/// Kind 10002 queda fuera de NIP-51: es NIP-65 y lo valida
/// lista_relays.dart (r ws(s) sin repetir, read/write).
///
/// NIP-51 lists, relay side: standard replaceable lists
/// (mute 10000, pinned 10001, bookmarks 10003, and so on)
/// and addressable sets with a `d` tag (follow sets 30000,
/// relay sets 30002, bookmark/curation/mute/emoji sets,
/// starter packs 39089, and more). Public items live in
/// tags; private items are NIP-44/NIP-04 encrypted in
/// `content`, which the relay cannot and must not read.
/// Replacement per author and kind (plus `d` for sets) is
/// already handled by NIP-01/SQLite; here only the shape
/// is validated: the item tags expected for each kind with
/// sound values, exactly one `d` on sets (on 30007 the `d`
/// is the muted kind), and no private items in plain text
/// in `content`. Kind 10002 is not NIP-51: it is NIP-65
/// and is validated by lista_relays.dart (ws(s) `r` tags,
/// no repeats, read/write markers).
library;


import 'evento.dart';
import 'limites.dart';

/// Kinds NIP-51 conocidos -> nombres de tag de ítem esperados.
///
/// Known NIP-51 kinds mapped to the item tag names they
/// are expected to carry.
const _itemsPorKind = <int, Set<String>>{
  // Listas estándar (reemplazables, una por autor).
  10000: {'p', 't', 'word', 'e'}, // mute
  10001: {'e'}, // pinned notes
  10003: {'e', 'a'}, // bookmarks
  10004: {'a'}, // communities (NIP-72)
  10005: {'e'}, // public chats (NIP-28)
  10006: {'relay'}, // blocked relays
  10007: {'relay'}, // search relays
  10008: {'a', 'e'}, // profile badges (NIP-58)
  10009: {'group', 'r'}, // simple groups (NIP-29)
  10012: {'relay', 'a'}, // relay feeds
  // 10013 no va acá: relays privados NIP-37, la lista va
  // cifrada en content sin tags públicos (lib/borrador.dart).
  10015: {'t', 'a'}, // interests
  10017: {'p'}, // git authors (NIP-34)
  10018: {'a'}, // git repositories (NIP-34)
  10020: {'p'}, // media follows
  10021: {'a'}, // favorite follow sets
  10026: {'a'}, // subscribed mute sets
  10030: {'emoji', 'a'}, // emojis (NIP-30)
  10050: {'relay'}, // DM relays (NIP-17)
  10054: {'p', 'url'}, // favorite podcasts
  10063: {'server'}, // blossom servers
  10064: {'p'}, // authored podcasts
  10101: {'p'}, // good wiki authors (NIP-54)
  10102: {'relay'}, // good wiki relays (NIP-54)
  10992: {'a'}, // slash commands
  // Sets (direccionables, varios por autor según `d`).
  30000: {'p'}, // follow sets
  30002: {'relay'}, // relay sets
  30003: {'e', 'a'}, // bookmark sets
  30004: {'a', 'e'}, // curation sets (artículos/notas)
  30005: {'e'}, // curation sets (videos)
  30006: {'e'}, // curation sets (pictures)
  30007: {'p'}, // kind mute sets, d = kind
  30008: {'a', 'e'}, // badge sets (NIP-58)
  30015: {'t'}, // interest sets
  30029: {'p', 't', 'word', 'e'}, // mute sets
  30030: {'emoji'}, // emoji sets (NIP-30)
  30267: {'a'}, // app curation sets
  // 31924 no va acá: es el calendario NIP-52 (lib/calendario.dart),
  // con title requerido y a solo a 31922/31923.
  39089: {'p'}, // starter packs
  39092: {'p'}, // media starter packs
};

/// Universo de tags de ítem: uno de estos fuera de lugar en un
/// kind es forma inválida; cualquier otro tag (expiration, alt,
/// client, title...) pasa, por compatibilidad hacia adelante.
///
/// The universe of item tags: one of these out of place on
/// a kind is an invalid shape; any other tag (expiration,
/// alt, client, title, and so on) passes, for forward
/// compatibility.
const _tagsItem = {
  'p',
  'e',
  'a',
  't',
  'word',
  'relay',
  'server',
  'emoji',
  'group',
  'r',
  'url',
};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _shortcode = RegExp(r'^[A-Za-z0-9_+-]+$');

bool _esCoordenada(String valor) {
  final i1 = valor.indexOf(':');
  if (i1 <= 0) return false;
  final i2 = valor.indexOf(':', i1 + 1);
  if (i2 < 0) return false;
  final kind = int.tryParse(valor.substring(0, i1));
  if (kind == null || kind < 0 || kind > 65535) return false;
  // El d puede contener ':' y puede ser vacío en reemplazables.
  return _hex64.hasMatch(valor.substring(i1 + 1, i2));
}

String? _motivoItem(List<String> tag) {
  final nombre = tag[0];
  if (tag.length < 2 || tag[1].isEmpty) {
    return 'invalid: ítem $nombre sin valor en lista NIP-51';
  }
  final valor = tag[1];
  switch (nombre) {
    case 'p':
    case 'e':
      if (!_hex64.hasMatch(valor)) {
        return 'invalid: ítem $nombre no es hex de 64 en lista NIP-51';
      }
    case 'a':
      if (!_esCoordenada(valor)) {
        return 'invalid: ítem a no es coordenada kind:pubkey:d '
            'en lista NIP-51';
      }
    case 't':
      if (valor.trim().isEmpty || valor.contains(RegExp(r'\s'))) {
        return 'invalid: ítem t no es hashtag en lista NIP-51';
      }
    case 'word':
      // La spec pide la palabra en minúsculas.
      if (valor != valor.toLowerCase() || valor.trim().isEmpty) {
        return 'invalid: ítem word debe ir en minúsculas en lista '
            'NIP-51';
      }
    case 'relay':
      if (!valor.startsWith('ws://') && !valor.startsWith('wss://')) {
        return 'invalid: ítem relay no es URL ws(s) en lista NIP-51';
      }
    case 'server':
    case 'r':
    case 'url':
      if (!valor.startsWith('https://') && !valor.startsWith('http://')) {
        return 'invalid: ítem $nombre no es URL http(s) en lista '
            'NIP-51';
      }
    case 'emoji':
      // ["emoji", shortcode, url] (NIP-30).
      if (!_shortcode.hasMatch(valor) ||
          tag.length < 3 ||
          !(tag[2].startsWith('https://') || tag[2].startsWith('http://'))) {
        return 'invalid: ítem emoji sin shortcode/URL en lista NIP-51';
      }
    case 'group':
      // ["group", id, relay-url, nombre?] (NIP-29).
      if (tag.length < 3 ||
          !(tag[2].startsWith('ws://') || tag[2].startsWith('wss://'))) {
        return 'invalid: ítem group sin relay ws(s) en lista NIP-51';
      }
  }
  return null;
}

/// null si no es lista/set NIP-51 o si está bien formado;
/// motivo de rechazo si no.
///
/// Null if the event is not a NIP-51 list/set or is well
/// formed; otherwise the rejection reason.
String? motivoListaInvalida(Evento evento) {
  final esperados = _itemsPorKind[evento.kind];
  if (esperados == null) return null;

  // Ítems privados: cifrados en content. Un array/objeto JSON en
  // texto plano es la lista privada sin cifrar: no se guarda.
  final contenido = evento.content.trim();
  if (contenido.startsWith('[') || contenido.startsWith('{')) {
    try {
      jsonDecodeAcotado(contenido);
      return 'invalid: ítems privados NIP-51 en texto plano, '
          'deben ir cifrados (NIP-44)';
    } catch (_) {
      // No es JSON: es ciphertext u otra cosa, no es asunto del relay.
    }
  }

  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  if (evento.esDireccionable) {
    // Set: el `d` es su identidad editable, exactamente uno.
    final ds = tags('d');
    if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
      return 'invalid: set NIP-51 kind ${evento.kind} exige '
          'exactamente un tag d no vacío';
    }
    if (evento.kind == 30007) {
      final kindSilenciado = int.tryParse(ds.single[1]);
      if (kindSilenciado == null ||
          kindSilenciado < 0 ||
          kindSilenciado > 65535) {
        return 'invalid: en kind mute set 30007 NIP-51 el tag d '
            'debe ser el kind silenciado';
      }
    }
    // Metadata opcional de set, sin duplicados ni vacíos.
    for (final nombre in ['title', 'image', 'description']) {
      final encontrados = tags(nombre);
      if (encontrados.length > 1) {
        return 'invalid: tag $nombre duplicado en set NIP-51';
      }
      if (encontrados.isEmpty) continue;
      final tag = encontrados.single;
      if (tag.length < 2 || tag[1].trim().isEmpty) {
        return 'invalid: tag $nombre vacío en set NIP-51';
      }
      if (nombre == 'image' &&
          !(tag[1].startsWith('https://') || tag[1].startsWith('http://'))) {
        return 'invalid: tag image de set NIP-51 no es URL http(s)';
      }
    }
  }

  for (final tag in evento.tags) {
    if (tag.isEmpty || !_tagsItem.contains(tag[0])) continue;
    if (!esperados.contains(tag[0])) {
      return 'invalid: ítem ${tag[0]} no va en lista NIP-51 '
          'kind ${evento.kind}';
    }
    final motivo = _motivoItem(tag);
    if (motivo != null) return motivo;
  }
  return null;
}
