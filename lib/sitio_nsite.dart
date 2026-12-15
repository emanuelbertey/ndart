/// NIP-5A, parte relay: sitios estáticos (nsites) servidos
/// desde blobs Blossom. El relay no hostea ni descarga nada:
/// guarda, difunde y filtra los manifiestos, que es lo que un
/// host server lee para resolver un sitio.
///
/// Tres kinds: raíz kind 15128 (reemplazable, un sitio por
/// autor, MUST NOT llevar `d`), nombrado kind 35128
/// (direccionable, `d` de 1-13 caracteres `[a-z0-9-]` sin
/// terminar en `-`, porque va pegado a los 50 caracteres
/// base36 de la pubkey en la etiqueta DNS) y snapshot kind
/// 5128 (regular, congela una versión: copia los `path` del
/// manifiesto, lleva exactamente un `a` a su raíz/nombrado y
/// exactamente un `x` agregado; el 5128 cae en el rango DVM
/// 5000-5999 de NIP-90 pero no es un pedido, ver dvm.dart).
///
/// Cada manifiesto lleva uno o más tags
/// `["path", "/absoluta/con-archivo.ext", "<sha256 hex64>"]`
/// sin repetir ruta (dos hashes para la misma ruta serían
/// ambiguos para el host). El tag `["x", "&lt;hex64>",
/// "aggregate"]` es SHOULD en raíz/nombrado y MUST en el
/// snapshot, y el relay lo recomputa: líneas
/// `<hash> <ruta>\n` ordenadas lexicográficamente, SHA-256
/// del UTF-8 concatenado. Un agregado que no coincide no
/// entra, porque indexaría una versión que no es la de los
/// `path` firmados.
///
/// Copia: un raíz/nombrado copiado de otro lleva exactamente
/// un `a` (padre inmediato) y un `A` (origen de la línea),
/// coordenadas 15128/35128 con hint ws(s) opcional; sin copia
/// no va ninguno, así que van los dos o ninguno, y ninguno
/// puede apuntar al propio manifiesto. En el snapshot el `a`
/// es obligatorio y el `A` solo si el origen era copia, así
/// que ahí el `A` es opcional pero único si viene.
///
/// Opcionales: `server` Blossom http(s) sin repetir,
/// `title`/`description` únicos no vacíos, `source` único
/// https o URL git `nostr://` (NIP-34) y `app` repetible
/// `["app", "<kind>:<pubkey>:<d>", "<relay ws(s)>"]` sin
/// repetir, que ata el sitio a un descriptor de app (p. ej.
/// 31990 NIP-89 o 32267 NIP-82). El `content` de los ejemplos
/// va vacío pero la spec no lo exige: no se toca. Tags
/// desconocidos y comunes (`alt`, `client`, `t`, expiration)
/// pasan y los validan sus propios NIP. Filtros: `#d` el
/// nombrado, `#x` la versión por agregado, `#a` snapshots y
/// copias de un manifiesto.
///
/// English: NIP-5A, relay side: static sites (nsites) served
/// from Blossom blobs. The relay hosts and downloads nothing:
/// it stores, broadcasts and filters the manifests, which is
/// what a host server reads to resolve a site.
///
/// Three kinds: root kind 15128 (replaceable, one site per
/// author, MUST NOT carry `d`), named kind 35128 (addressable,
/// `d` of 1-13 `[a-z0-9-]` characters not ending in `-`,
/// because it sits next to the 50 base36 characters of the
/// pubkey in the DNS label) and snapshot kind 5128 (regular,
/// freezes a version: it copies the manifest `path` tags,
/// carries exactly one `a` to its root/named manifest and
/// exactly one aggregate `x`; 5128 falls in the NIP-90 DVM
/// range 5000-5999 but is not a request, see dvm.dart).
///
/// Each manifest carries one or more
/// `["path", "/absolute/with-file.ext", "&lt;sha256 hex64&gt;"]`
/// tags with no repeated path (two hashes for the same path
/// would be ambiguous for the host). The
/// `["x", "&lt;hex64&gt;", "aggregate"]` tag is SHOULD on
/// root/named and MUST on the snapshot, and the relay
/// recomputes it: `hash space path` lines sorted
/// lexicographically, SHA-256 of the concatenated UTF-8. A
/// mismatched aggregate does not get in, because it would
/// index a version other than the one in the signed `path`
/// tags.
///
/// Copy: a root/named manifest copied from another carries
/// exactly one `a` (immediate parent) and one `A` (lineage
/// origin), 15128/35128 coordinates with an optional ws(s)
/// hint; without a copy neither appears, so both or neither,
/// and neither may point at the manifest itself. On the
/// snapshot `a` is mandatory and `A` only if the origin was
/// itself a copy, so there `A` is optional but unique when
/// present.
///
/// Optional tags: non-repeated Blossom `server` http(s) URLs,
/// unique non-empty `title`/`description`, a unique `source`
/// (https or a `nostr://` git URL, NIP-34) and repeatable
/// `["app", "&lt;kind&gt;:&lt;pubkey&gt;:&lt;d&gt;", "&lt;relay ws(s)&gt;"]`
/// without repeats, tying the site to an app descriptor (for
/// example 31990 NIP-89 or 32267 NIP-82). Example `content`
/// is empty but the spec does not require it: it is left
/// untouched. Unknown and common tags (`alt`, `client`, `t`,
/// expiration) pass through and are validated by their own
/// NIPs. Filters: `#d` for the named site, `#x` for the
/// version by aggregate, `#a` for snapshots and copies of a
/// manifest.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'evento.dart';
import 'hex.dart';

/// Kind 5128: snapshot freezing one manifest version.
/// Kind 5128: snapshot que congela una versión del manifiesto.
const kindSnapshotNsite = 5128;

/// Kind 15128: root manifest, one site per author, no `d` tag.
/// Kind 15128: manifiesto raíz, un sitio por autor, sin `d`.
const kindRaizNsite = 15128;

/// Kind 35128: named manifest, addressable by its `d` tag.
/// Kind 35128: manifiesto nombrado, direccionable por su `d`.
const kindNombradoNsite = 35128;

String _invalido(String detalle) => 'invalid: $detalle (NIP-5A)';

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

bool _url(String valor, Set<String> esquemas) {
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

/// `d` de sitio nombrado: 1-13 de `[a-z0-9-]`, sin `-` final.
bool _dNombrado(String d) {
  if (d.isEmpty || d.length > 13 || d.endsWith('-')) return false;
  for (final c in d.codeUnits) {
    final ok = (c >= 0x61 && c <= 0x7a) || // a-z
        (c >= 0x30 && c <= 0x39) || // 0-9
        c == 0x2d; // -
    if (!ok) return false;
  }
  return true;
}

/// Ruta absoluta que termina en archivo con extensión, sin
/// segmentos vacíos, `.` ni `..`, ni blancos/controles/`?#\`.
bool _ruta(String ruta) {
  if (!ruta.startsWith('/') || ruta.length < 2) return false;
  for (final c in ruta.codeUnits) {
    if (c <= 0x20 || c == 0x7f || c == 0x5c || c == 0x3f || c == 0x23) {
      return false;
    }
  }
  final segmentos = ruta.substring(1).split('/');
  for (final s in segmentos) {
    if (s.isEmpty || s == '.' || s == '..') return false;
  }
  final archivo = segmentos.last;
  final punto = archivo.lastIndexOf('.');
  return punto > 0 && punto < archivo.length - 1;
}

/// Hash agregado de los tags `path` ya validados, como manda
/// la spec: líneas `<hash> <ruta>\n` ordenadas, SHA-256 UTF-8.
///
/// English: aggregate hash of the already validated `path`
/// tags, as the spec requires: sorted `hash space path`
/// lines each ending in a newline, SHA-256 over the UTF-8.
String hashAgregadoNsite(List<List<String>> paths) {
  final lineas = [for (final t in paths) '${t[2]} ${t[1]}\n']..sort();
  return sha256.convert(utf8.encode(lineas.join())).toString();
}

/// Coordenada de manifiesto `15128:<pubkey>:` o
/// `35128:<pubkey>:<d válido>`, o null si no es eso.
String? _coordenadaManifiesto(List<String> tag, String nombre) {
  if (tag.length < 2 || tag.length > 3) {
    return 'tag $nombre debe ser ["$nombre", '
        '"15128|35128:<pubkey>:<d>", <hint ws(s) opcional>]';
  }
  if (tag.length == 3 && !_url(tag[2], {'ws', 'wss'})) {
    return 'hint del tag $nombre no es URL ws(s)';
  }
  final valor = tag[1];
  final i1 = valor.indexOf(':');
  final i2 = i1 < 0 ? -1 : valor.indexOf(':', i1 + 1);
  if (i1 <= 0 || i2 < 0) {
    return 'tag $nombre no es coordenada de manifiesto nsite';
  }
  final kind = valor.substring(0, i1);
  final pubkey = valor.substring(i1 + 1, i2);
  final d = valor.substring(i2 + 1);
  if (!esHexMinuscula(pubkey, 64) ||
      (kind == '$kindRaizNsite' && d.isNotEmpty) ||
      (kind == '$kindNombradoNsite' && !_dNombrado(d)) ||
      (kind != '$kindRaizNsite' && kind != '$kindNombradoNsite')) {
    return 'tag $nombre no es coordenada 15128/35128 de nsite';
  }
  return null;
}

/// null si no es manifiesto/snapshot NIP-5A o si está bien
/// formado; motivo de rechazo si no.
///
/// English: null when the event is not a NIP-5A
/// manifest/snapshot or when it is well formed; otherwise
/// the rejection reason.
String? motivoSitioNsiteInvalido(Evento evento) {
  final kind = evento.kind;
  if (kind != kindSnapshotNsite &&
      kind != kindRaizNsite &&
      kind != kindNombradoNsite) {
    return null;
  }
  final esSnapshot = kind == kindSnapshotNsite;

  // Identidad: raíz sin d, nombrado con d canónico único,
  // snapshot regular sin d (su identidad es el id).
  final ds = _tags(evento, 'd');
  if (kind == kindNombradoNsite) {
    if (ds.length != 1 || ds.single.length != 2 || !_dNombrado(ds.single[1])) {
      return _invalido('sitio nombrado 35128 exige un solo tag d '
          'de 1-13 [a-z0-9-] sin terminar en -');
    }
  } else if (ds.isNotEmpty) {
    return _invalido(kind == kindRaizNsite
        ? 'sitio raíz 15128 no lleva tag d'
        : 'snapshot 5128 no lleva tag d');
  }

  // path: uno o más, ruta absoluta con archivo, hash hex64,
  // sin repetir ruta.
  final paths = _tags(evento, 'path');
  if (paths.isEmpty) {
    return _invalido('manifiesto kind $kind sin tags path');
  }
  final rutas = <String>{};
  for (final tag in paths) {
    if (tag.length != 3) {
      return _invalido('tag path debe ser '
          '["path", "/ruta/archivo.ext", "<sha256 hex64>"]');
    }
    if (!_ruta(tag[1])) {
      return _invalido('path "${tag[1]}" no es ruta absoluta '
          'terminada en archivo con extensión');
    }
    if (!esHexMinuscula(tag[2], 64)) {
      return _invalido('hash del path "${tag[1]}" no es '
          'sha256 hex64 en minúscula');
    }
    if (!rutas.add(tag[1])) {
      return _invalido('path "${tag[1]}" repetido');
    }
  }

  // x agregado: MUST en snapshot, SHOULD en raíz/nombrado;
  // si viene, uno solo y tiene que ser el de los path.
  final xs = _tags(evento, 'x');
  if (esSnapshot && xs.length != 1) {
    return _invalido('snapshot 5128 exige exactamente un tag '
        'x aggregate');
  }
  if (xs.length > 1) {
    return _invalido('tag x aggregate duplicado');
  }
  if (xs.isNotEmpty) {
    final x = xs.single;
    if (x.length != 3 || x[2] != 'aggregate' || !esHexMinuscula(x[1], 64)) {
      return _invalido('tag x debe ser '
          '["x", "<sha256 hex64>", "aggregate"]');
    }
    if (x[1] != hashAgregadoNsite(paths)) {
      return _invalido('x aggregate no coincide con el hash '
          'de los tags path');
    }
  }

  // a/A: snapshot con a obligatorio y A opcional; raíz/
  // nombrado copiado con los dos, sin copia con ninguno.
  final as = _tags(evento, 'a');
  final origenes = _tags(evento, 'A');
  if (esSnapshot) {
    if (as.length != 1) {
      return _invalido('snapshot 5128 exige exactamente un tag a '
          'a su manifiesto 15128/35128');
    }
    if (origenes.length > 1) {
      return _invalido('tag A duplicado en snapshot 5128');
    }
  } else if (as.length != origenes.length || as.length > 1) {
    return _invalido('sitio copiado lleva exactamente un tag a '
        '(padre) y un tag A (origen); sin copia, ninguno');
  }
  for (final (nombre, tags) in [('a', as), ('A', origenes)]) {
    for (final tag in tags) {
      final motivo = _coordenadaManifiesto(tag, nombre);
      if (motivo != null) return _invalido(motivo);
    }
  }
  if (!esSnapshot && as.isNotEmpty) {
    final propia = kind == kindRaizNsite
        ? '$kindRaizNsite:${evento.pubkey}:'
        : '$kindNombradoNsite:${evento.pubkey}:${ds.single[1]}';
    if (as.single[1] == propia || origenes.single[1] == propia) {
      return _invalido('un sitio copiado no puede ser su propio '
          'padre ni su propio origen');
    }
  }

  // server Blossom: http(s) sin repetir.
  final servidores = <String>{};
  for (final tag in _tags(evento, 'server')) {
    if (tag.length != 2 || !_url(tag[1], {'http', 'https'})) {
      return _invalido('tag server debe ser '
          '["server", "<URL http(s) Blossom>"]');
    }
    if (!servidores.add(tag[1])) {
      return _invalido('tag server repetido: ${tag[1]}');
    }
  }

  // title/description/source: únicos si vienen.
  for (final nombre in ['title', 'description', 'source']) {
    final tags = _tags(evento, nombre);
    if (tags.length > 1) {
      return _invalido('tag $nombre duplicado');
    }
    if (tags.isEmpty) continue;
    final tag = tags.single;
    if (tag.length != 2 || tag[1].trim().isEmpty) {
      return _invalido('tag $nombre debe ser ["$nombre", <valor>] '
          'no vacío');
    }
    if (nombre == 'title' &&
        tag[1].codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
      return _invalido('title de una sola línea, sin controles');
    }
    if (nombre == 'source' &&
        !_url(tag[1], {'https'}) &&
        !(tag[1].startsWith('nostr://') &&
            tag[1].length > 'nostr://'.length &&
            !tag[1].contains(RegExp(r'\s')))) {
      return _invalido('source debe ser URL https o git nostr://');
    }
  }

  // app: coordenada direccionable + relay hint, sin repetir.
  final apps = <String>{};
  for (final tag in _tags(evento, 'app')) {
    if (tag.length != 3 || !_url(tag[2], {'ws', 'wss'})) {
      return _invalido('tag app debe ser '
          '["app", "<kind>:<pubkey>:<d>", "<relay ws(s)>"]');
    }
    final valor = tag[1];
    final i1 = valor.indexOf(':');
    final i2 = i1 < 0 ? -1 : valor.indexOf(':', i1 + 1);
    final kindApp = i1 <= 0 ? null : int.tryParse(valor.substring(0, i1));
    if (i2 < 0 ||
        kindApp == null ||
        kindApp < 30000 ||
        kindApp > 39999 ||
        !esHexMinuscula(valor.substring(i1 + 1, i2), 64) ||
        valor.substring(i2 + 1).isEmpty) {
      return _invalido('tag app no es coordenada direccionable '
          'kind:pubkey:d');
    }
    if (!apps.add(valor)) {
      return _invalido('tag app repetido: $valor');
    }
  }
  return null;
}
