/// NIP-87 descubrimiento de mints ecash, parte relay: kind
/// 38172 (anuncio Cashu), 38173 (anuncio Fedimint) y 38000
/// (recomendación de un usuario), los tres direccionables
/// (reemplazo por autor+kind+`d` y filtros `#d`/`#k`/`#u`/`#a`
/// ya los resuelven NIP-01/SQLite; acá solo se valida la forma
/// para que un anuncio roto no se guarde ni pise el válido).
/// El relay no se conecta al mint ni verifica que exista o que
/// sea honesto: descubrir y confiar es del cliente (la spec
/// misma advierte contra consultar anuncios sin red de
/// confianza); acá solo entra lo bien formado.
///
/// Anuncio (38172/38173): exactamente un `d` sin espacios (la
/// spec dice que SHOULD ser la pubkey del mint Cashu / el id
/// de la federación, sin fijar formato, así que no se exige
/// hex), al menos un `u` de conexión sin repetir —URL http(s)
/// en Cashu, código de invitación `fed11…` en Fedimint, con
/// marca opcional `cashu`/`fedimint` coherente con el kind—,
/// `nuts` (solo Cashu) o `modules` (solo Fedimint) a lo sumo
/// uno, lista separada por comas sin repetir, y `n` a lo sumo
/// uno con la red de la spec (mainnet/testnet/signet/regtest).
/// `content` vacío o metadata tipo kind 0: objeto JSON.
///
/// Recomendación (38000): un `d` (el identificador del mint
/// recomendado) y un `k` con el kind recomendado
/// (`38172`/`38173`), como define la parte principal de la
/// spec; el ejemplo final de la spec, que recomienda dos
/// mints en un evento sin `d`/`k`, contradice esa definición
/// y el reemplazo direccionable, así que no se acepta.
/// `u` opcionales de conexión (varios, sin repetir, marca
/// opcional coherente con `k` y forma según el tipo: URL
/// http(s) para Cashu, `fed11…` para Fedimint) y `a`
/// opcionales a la coordenada del anuncio
/// (`<k>:<pubkey>:<d>`, mismo `k` y mismo `d` que la
/// recomendación, hint ws(s) y marca opcionales). `content`
/// es la reseña libre, puede ir vacío.
///
/// Tags desconocidos pasan (`alt`, `t`, … los validan sus
/// NIP): cada cliente agrega los suyos sin que el relay los
/// entienda. `nuts` en un anuncio Fedimint o `modules` en uno
/// Cashu se rechaza: es el anuncio del otro tipo mal copiado.
///
/// NIP-87 ecash mint discovery, relay side: kind 38172
/// (Cashu announcement), 38173 (Fedimint announcement) and
/// 38000 (a user's recommendation), all three addressable
/// (replacement by author+kind+`d` and `#d`/`#k`/`#u`/`#a`
/// filters are already handled by NIP-01/SQLite; here only
/// the shape is validated, so a broken announcement is
/// neither stored nor overwrites the valid one). The relay
/// does not connect to the mint nor check that it exists or
/// is honest: discovering and trusting is the client's job
/// (the spec itself warns against querying announcements
/// without a web of trust); here only well-formed events
/// get in.
///
/// Announcement (38172/38173): exactly one whitespace-free
/// `d` (the spec says it SHOULD be the Cashu mint pubkey /
/// the federation id, without fixing a format, so hex is
/// not required), at least one non-repeated `u` connection
/// tag — an http(s) URL for Cashu, a `fed11…` invite code
/// for Fedimint, with an optional `cashu`/`fedimint` marker
/// matching the kind —, `nuts` (Cashu only) or `modules`
/// (Fedimint only) at most once, a comma-separated list
/// without repeats, and `n` at most once with the spec's
/// network (mainnet/testnet/signet/regtest). `content` is
/// empty or kind-0-like metadata: a JSON object.
///
/// Recommendation (38000): one `d` (the recommended mint's
/// identifier) and one `k` with the recommended kind
/// (`38172`/`38173`), as the main part of the spec defines;
/// the spec's final example, recommending two mints in one
/// event without `d`/`k`, contradicts that definition and
/// addressable replacement, so it is not accepted. Optional
/// `u` connection tags (several, non-repeated, optional
/// marker matching `k` and shape by type: http(s) URL for
/// Cashu, `fed11…` for Fedimint) and optional `a` tags to
/// the announcement coordinate (kind, pubkey and `d` joined
/// by colons, same `k` and same `d` as the recommendation,
/// optional ws(s) hint and marker). `content` is the free
/// review and may be empty.
///
/// Unknown tags pass through (`alt`, `t`, … are validated
/// by their own NIPs): each client adds its own without the
/// relay understanding them. `nuts` in a Fedimint
/// announcement or `modules` in a Cashu one is rejected: it
/// is the other type's announcement copied by mistake.
library;


import 'evento.dart';
import 'limites.dart';

/// Kind 38000: a user's recommendation of an ecash mint.
const kindMintRecommendation = 38000;

/// Kind 38172: a Cashu mint announcement.
const kindMintCashu = 38172;

/// Kind 38173: a Fedimint federation announcement.
const kindMintFedimint = 38173;

final _sinEspacios = RegExp(r'^\S+$');
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _invitacionFedimint = RegExp(r'^fed11[a-z0-9]+$');
final _enteroPositivo = RegExp(r'^[1-9]\d*$');
final _modulo = RegExp(r'^[a-z0-9][a-z0-9_-]*$');

const _redes = {'mainnet', 'testnet', 'signet', 'regtest'};

String _invalido(String detalle) => 'invalid: $detalle (NIP-87)';

bool _urlHttp(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      _sinEspacios.hasMatch(valor);
}

bool _urlWs(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      _sinEspacios.hasMatch(valor);
}

/// Marca esperada según el kind de mint recomendado/anunciado.
///
/// Expected marker for the recommended/announced mint kind.
String _marca(int kindMint) => kindMint == kindMintCashu ? 'cashu' : 'fedimint';

/// Forma de un tag `u` de conexión según el tipo de mint;
/// null si está bien. [marca] es el tercer elemento opcional.
///
/// Shape of a `u` connection tag by mint type; null when it
/// is fine. The optional third element is the marker.
String? _motivoConexion(List<String> tag, int kindMint) {
  if (tag.length < 2 || tag.length > 3) {
    return _invalido('tag u debe ser ["u", <conexión>, <marca>?]');
  }
  if (tag.length == 3 && tag[2] != _marca(kindMint)) {
    return _invalido('marca "${tag[2]}" del tag u no es "${_marca(kindMint)}" '
        'para kind $kindMint');
  }
  if (kindMint == kindMintCashu && !_urlHttp(tag[1])) {
    return _invalido('tag u de mint Cashu debe ser URL http(s) del mint');
  }
  if (kindMint == kindMintFedimint && !_invitacionFedimint.hasMatch(tag[1])) {
    return _invalido('tag u de Fedimint debe ser código de invitación fed11…');
  }
  return null;
}

/// Lista separada por comas (`nuts`/`modules`): cada ítem con
/// su forma y sin repetir; null si está bien.
///
/// Comma-separated list (`nuts`/`modules`): each item in
/// shape and without repeats; null when it is fine.
String? _motivoListaCsv(String nombre, String valor, RegExp forma) {
  final items = valor.split(',');
  final vistos = <String>{};
  for (final item in items) {
    if (!forma.hasMatch(item)) {
      return _invalido(
          'tag $nombre debe ser lista separada por comas sin espacios');
    }
    if (!vistos.add(item)) {
      return _invalido('tag $nombre repite "$item"');
    }
  }
  return null;
}

/// null si no es un kind NIP-87 o si está bien formado; motivo
/// de rechazo si no.
///
/// Returns null when [evento] is not a NIP-87 kind or is
/// well formed; otherwise the rejection reason. Checks the
/// single whitespace-free `d`, the `u` connection tags and
/// their markers, `nuts`/`modules` and `n` on announcements
/// (38172/38173), and `k`, `u` and `a` on recommendations
/// (38000), as described in the library documentation.
String? invalidMintEcashReason(Evento evento) {
  if (evento.kind != kindMintRecommendation &&
      evento.kind != kindMintCashu &&
      evento.kind != kindMintFedimint) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  // El d es la identidad direccionable: sin él (o con dos) el
  // anuncio/recomendación no se puede reemplazar ni consultar.
  final ds = tags('d');
  if (ds.length != 1 ||
      ds.single.length != 2 ||
      !_sinEspacios.hasMatch(ds.single[1])) {
    return _invalido(
        'kind ${evento.kind} exige exactamente un tag d sin espacios');
  }
  final d = ds.single[1];

  if (evento.kind == kindMintRecommendation) {
    final kas = tags('k');
    if (kas.length != 1 ||
        kas.single.length != 2 ||
        (kas.single[1] != '$kindMintCashu' &&
            kas.single[1] != '$kindMintFedimint')) {
      return _invalido('recomendación 38000 exige un tag k "38172" o "38173"');
    }
    final kindMint = int.parse(kas.single[1]);

    final conexiones = <String>{};
    for (final tag in tags('u')) {
      final motivo = _motivoConexion(tag, kindMint);
      if (motivo != null) return motivo;
      if (!conexiones.add(tag[1])) {
        return _invalido('tag u repetido en recomendación: ${tag[1]}');
      }
    }
    final coordenadas = <String>{};
    for (final tag in tags('a')) {
      if (tag.length < 2 || tag.length > 4) {
        return _invalido(
            'tag a debe ser ["a", "<kind>:<pubkey>:<d>", <hint>?, <marca>?]');
      }
      final partes = tag[1].split(':');
      if (partes.length < 3 ||
          partes[0] != '$kindMint' ||
          !_hex64.hasMatch(partes[1]) ||
          partes.sublist(2).join(':') != d) {
        return _invalido(
            'tag a de recomendación debe apuntar a $kindMint:<pubkey>:$d');
      }
      if (tag.length >= 3 && tag[2].isNotEmpty && !_urlWs(tag[2])) {
        return _invalido('hint del tag a debe ser URL ws(s) del relay');
      }
      if (tag.length == 4 && tag[3] != _marca(kindMint)) {
        return _invalido(
            'marca "${tag[3]}" del tag a no es "${_marca(kindMint)}" '
            'para kind $kindMint');
      }
      if (!coordenadas.add(tag[1])) {
        return _invalido('tag a repetido en recomendación: ${tag[1]}');
      }
    }
    return null;
  }

  // Anuncio Cashu/Fedimint.
  final kindMint = evento.kind;
  final conexiones = tags('u');
  if (conexiones.isEmpty) {
    return _invalido(
        'anuncio kind $kindMint sin tag u: no dice cómo conectarse');
  }
  final vistos = <String>{};
  for (final tag in conexiones) {
    final motivo = _motivoConexion(tag, kindMint);
    if (motivo != null) return motivo;
    if (!vistos.add(tag[1])) {
      return _invalido('tag u repetido en anuncio: ${tag[1]}');
    }
  }

  final propio = kindMint == kindMintCashu ? 'nuts' : 'modules';
  final ajeno = kindMint == kindMintCashu ? 'modules' : 'nuts';
  if (tags(ajeno).isNotEmpty) {
    return _invalido(
        'tag $ajeno es del otro tipo de mint, no de kind $kindMint');
  }
  final listas = tags(propio);
  if (listas.length > 1) {
    return _invalido('tag $propio duplicado en anuncio kind $kindMint');
  }
  if (listas.isNotEmpty) {
    final tag = listas.single;
    if (tag.length != 2) {
      return _invalido('tag $propio debe ser ["$propio", "<lista>"]');
    }
    final motivo = _motivoListaCsv(
        propio, tag[1], kindMint == kindMintCashu ? _enteroPositivo : _modulo);
    if (motivo != null) return motivo;
  }

  final redes = tags('n');
  if (redes.length > 1) {
    return _invalido('tag n duplicado en anuncio kind $kindMint');
  }
  if (redes.isNotEmpty &&
      (redes.single.length != 2 || !_redes.contains(redes.single[1]))) {
    return _invalido('tag n debe ser mainnet, testnet, signet o regtest');
  }

  if (evento.content.isNotEmpty) {
    dynamic metadata;
    try {
      metadata = jsonDecodeAcotado(evento.content);
    } catch (_) {
      metadata = null;
    }
    if (metadata is! Map) {
      return _invalido('content de anuncio kind $kindMint debe ir vacío o ser '
          'metadata JSON tipo kind 0');
    }
  }
  return null;
}
