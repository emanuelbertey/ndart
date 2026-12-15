/// NIP-89 manejadores de aplicación recomendados, parte relay:
/// descubrir qué app abre un kind desconocido. La app publica
/// su ficha kind 31990 (direccionable, `d` = id aleatorio,
/// un tag `k` por kind que maneja, plantillas de URL por
/// plataforma con el placeholder `<bech32>` que el cliente
/// reemplaza por la entidad NIP-19, y `content` opcional
/// tipo metadata kind 0; vacío = usar el kind 0 del autor).
/// Un usuario recomienda apps con kind 31989 (direccionable,
/// `d` = el kind recomendado, un tag `a` por ficha 31990 con
/// relay hint y plataforma opcionales). El flujo del cliente
/// es REQ 31989 `#d`=[kind] de su red de confianza y después
/// buscar la ficha 31990 por coordenada, o directo REQ 31990
/// `#k`=[kind]. Acá solo se valida la forma; qué app es
/// confiable lo decide el cliente con su red, no el relay.
///
/// También se valida el tag `client` donde aparezca:
/// `["client", &lt;nombre>, &lt;coordenada 31990 opcional>,
/// &lt;relay hint ws(s) opcional>]`, a lo sumo uno por evento.
///
/// Decisiones donde la spec dice SHOULD o calla: el relay
/// hint y la plataforma del tag `a` de 31989 son opcionales
/// (con 3 elementos el tercero puede ser hint o plataforma,
/// y hint vacío vale como hueco si viene plataforma); una
/// recomendación sin tags `a` entra, porque al ser
/// direccionable reemplaza a la anterior y así se retira una
/// recomendación; en 31990 no se exige tag de plataforma
/// conocido (web/ios/android se validan, otra plataforma
/// futura pasa como tag desconocido) ni que la plantilla
/// traiga `<bech32>` (el MUST de reemplazarlo es del
/// cliente); `latest`/`next` apuntan a manifiestos de sitio
/// kind 35128 con hint ws(s) opcional, a lo sumo uno de cada
/// uno, y la pubkey puede diferir de la de la ficha.
///
/// NIP-89 recommended application handlers, relay side:
/// discovering which app opens an unknown kind. An app
/// publishes its handler card, kind 31990 (addressable,
/// `d` = random id, one `k` tag per kind it handles,
/// per-platform URL templates with the `<bech32>`
/// placeholder the client replaces with the NIP-19 entity,
/// and optional kind-0-like metadata in `content`; empty
/// means use the author's kind 0). A user recommends apps
/// with kind 31989 (addressable, `d` = the recommended
/// kind, one `a` tag per 31990 card with optional relay
/// hint and platform). The client flow is REQ 31989
/// `#d`=[kind] from its web of trust, then fetch the 31990
/// card by coordinate, or directly REQ 31990 `#k`=[kind].
/// Only the shape is validated here; which app is
/// trustworthy is decided by the client with its network,
/// not by the relay.
///
/// The `client` tag is also validated wherever it appears:
/// `["client", &lt;name>, &lt;optional 31990 coordinate>,
/// &lt;optional ws(s) relay hint>]`, at most one per event.
///
/// Decisions where the spec says SHOULD or stays silent:
/// the relay hint and platform of the 31989 `a` tag are
/// optional (with 3 elements the third may be a hint or a
/// platform, and an empty hint works as a placeholder when
/// a platform follows); a recommendation without `a` tags
/// is accepted, because being addressable it replaces the
/// previous one and so withdraws a recommendation; in
/// 31990 no known platform tag is required (web/ios/
/// android are validated, a future platform passes as an
/// unknown tag) nor must the template carry `<bech32>`
/// (the MUST to replace it is the client's); `latest`/
/// `next` point to kind 35128 site manifests with an
/// optional ws(s) hint, at most one of each, and the
/// pubkey may differ from the card's.
library;


import 'evento.dart';
import 'identificador_dns.dart';
import 'limites.dart';

/// Kind 31989: a user's recommendation of apps for the
/// kind named in the `d` tag.
const kindRecomendacionApp = 31989;

/// Kind 31990: an app's handler card, declaring the kinds
/// it handles with `k` tags.
const kindFichaApp = 31990;

/// Kind 35128: site manifest a 31990 card may point to
/// with its `latest`/`next` tags.
const kindManifiestoSitio = 35128;

final _kindCanonico = RegExp(r'^(0|[1-9]\d*)$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _plataforma = RegExp(r'^[a-z0-9][a-z0-9_-]*$');
final _entidad = RegExp(r'^[a-z][a-z0-9]*$');

const _plataformasConocidas = {'web', 'ios', 'android'};

String _invalido(String detalle) => 'invalid: $detalle (NIP-89)';

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Kind como valor de tag `d`/`k`: decimal canónico (sin
/// ceros a la izquierda, así el filtro `#d`/`#k` matchea el
/// string exacto que pide el cliente) en el rango NIP-01.
bool _esKind(String valor) {
  if (!_kindCanonico.hasMatch(valor)) return false;
  final kind = int.tryParse(valor);
  return kind != null && kind <= 65535;
}

/// Coordenada `kind:pubkey:d` parseada, o null si no tiene
/// esa forma. El `d` puede traer `:` adentro.
({int kind, String pubkey, String d})? _parsearCoordenada(String valor) {
  final m = _coordenada.firstMatch(valor);
  if (m == null) return null;
  final kind = int.tryParse(m.group(1)!);
  if (kind == null || kind > 65535) return null;
  return (kind: kind, pubkey: m.group(2)!, d: m.group(3)!);
}

bool _urlValida(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

bool _esHint(String valor) => _urlValida(valor, {'ws', 'wss'});

/// Tag `client` en cualquier kind: null si está bien.
String? _motivoClient(Evento evento) {
  final clientes = _tags(evento, 'client');
  if (clientes.length > 1) {
    return _invalido('tag client duplicado, a lo sumo uno por evento');
  }
  if (clientes.isEmpty) return null;
  final tag = clientes.single;
  if (tag.length < 2 || tag.length > 4 || tag[1].trim().isEmpty) {
    return _invalido('tag client debe ser ["client", <nombre>, '
        '<coordenada 31990 opcional>, <relay hint ws(s) opcional>]');
  }
  if (tag.length >= 3) {
    final coord = _parsearCoordenada(tag[2]);
    if (coord == null || coord.kind != kindFichaApp || coord.d.isEmpty) {
      return _invalido('tag client con dirección que no es '
          'coordenada de ficha 31990:pubkey:d');
    }
  }
  if (tag.length == 4 && !_esHint(tag[3])) {
    return _invalido('tag client con relay hint que no es ws(s)');
  }
  return null;
}

/// Un solo tag `d` de 2 elementos; devuelve su valor o el
/// motivo de rechazo en [error].
({String? valor, String? error}) _unicoD(Evento evento, String que) {
  final ds = _tags(evento, 'd');
  if (ds.length != 1 || ds.single.length != 2) {
    return (
      valor: null,
      error: _invalido('$que exige un solo tag d con su valor')
    );
  }
  return (valor: ds.single[1], error: null);
}

/// Kind 31989: recomendación de apps para el kind del `d`.
String? _motivoRecomendacion(Evento evento) {
  final d = _unicoD(evento, 'recomendación 31989');
  if (d.error != null) return d.error;
  if (!_esKind(d.valor!)) {
    return _invalido('tag d de 31989 debe ser el kind '
        'recomendado, decimal canónico 0-65535');
  }
  final vistos = <String>{};
  for (final tag in _tags(evento, 'a')) {
    if (tag.length < 2 || tag.length > 4) {
      return _invalido('tag a de 31989 debe ser ["a", '
          '"31990:pubkey:d", <relay hint opcional>, '
          '<plataforma opcional>]');
    }
    final coord = _parsearCoordenada(tag[1]);
    if (coord == null || coord.kind != kindFichaApp || coord.d.isEmpty) {
      return _invalido('tag a de 31989 debe apuntar a una '
          'ficha 31990:pubkey:d');
    }
    // Tercer elemento: relay hint, plataforma, o hueco vacío
    // si la plataforma viene en el cuarto.
    String? plataforma;
    if (tag.length >= 3 && tag[2].isNotEmpty) {
      if (_esHint(tag[2])) {
        // hint válido, la plataforma puede venir después
      } else if (tag.length == 3 && _plataforma.hasMatch(tag[2])) {
        plataforma = tag[2];
      } else {
        return _invalido('tag a de 31989 con tercer elemento que '
            'no es relay hint ws(s) ni plataforma');
      }
    }
    if (tag.length == 4) {
      if (!_plataforma.hasMatch(tag[3])) {
        return _invalido('tag a de 31989 con plataforma inválida '
            '(minúsculas, sin espacios)');
      }
      plataforma = tag[3];
    }
    if (!vistos.add('${tag[1]}|${plataforma ?? ''}')) {
      return _invalido('tag a repetido en 31989 para la misma '
          'ficha y plataforma');
    }
  }
  return null;
}

/// `content` de 31990: vacío o metadata tipo kind 0.
String? _motivoContenidoFicha(Evento evento) {
  if (evento.content.isEmpty) return null;
  Object? datos;
  try {
    datos = jsonDecodeAcotado(evento.content);
  } catch (_) {
    return _invalido('content de 31990 debe ser vacío o un '
        'objeto JSON tipo metadata kind 0');
  }
  if (datos is! Map<String, dynamic>) {
    return _invalido('content de 31990 debe ser vacío o un '
        'objeto JSON tipo metadata kind 0');
  }
  const camposTexto = {
    'name',
    'display_name',
    'about',
    'picture',
    'website',
    'banner',
    'nip05',
    'lud16',
    'lud06',
  };
  const camposUrl = {'picture', 'website', 'banner'};
  for (final campo in camposTexto) {
    final valor = datos[campo];
    if (valor == null) continue;
    if (valor is! String) {
      return _invalido('campo $campo de la ficha 31990 debe '
          'ser string');
    }
    if (camposUrl.contains(campo) &&
        valor.isNotEmpty &&
        !_urlValida(valor, {'http', 'https'})) {
      return _invalido('campo $campo de la ficha 31990 no es '
          'URL http(s)');
    }
    // El content es metadata tipo kind 0: nip05 con la misma
    // forma NIP-05 que en el perfil (vacío = sin identificador).
    if (campo == 'nip05' &&
        valor.isNotEmpty &&
        !esIdentificadorNip05Valido(valor)) {
      return 'invalid: campo nip05 de la ficha 31990 no es un '
          'identificador DNS <local-part>@<domain> válido '
          '(NIP-05)';
    }
  }
  final bot = datos['bot'];
  if (bot != null && bot is! bool) {
    return _invalido('campo bot de la ficha 31990 debe ser booleano');
  }
  return null;
}

/// Plantilla de URL de plataforma: sin espacios; `web` exige
/// http(s) con host, `ios`/`android` una URI absoluta (esquema
/// propio o https). El placeholder `<bech32>` se sustituye
/// antes de parsear para que no rompa la URI.
bool _plantillaValida(String plataforma, String valor) {
  if (valor.isEmpty || valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor.replaceAll('<bech32>', 'bech32'));
  if (uri == null || uri.scheme.isEmpty) return false;
  if (plataforma == 'web') {
    return (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }
  return true;
}

/// Kind 31990: ficha de la app que maneja kinds.
String? _motivoFicha(Evento evento) {
  final d = _unicoD(evento, 'ficha 31990');
  if (d.error != null) return d.error;
  if (d.valor!.isEmpty) {
    return _invalido('tag d de 31990 no puede ser vacío, es el '
        'id de la ficha');
  }

  final ks = _tags(evento, 'k');
  if (ks.isEmpty) {
    return _invalido('ficha 31990 sin tag k: no declara qué '
        'kind maneja');
  }
  final kindsVistos = <String>{};
  for (final tag in ks) {
    if (tag.length != 2 || !_esKind(tag[1])) {
      return _invalido('tag k de 31990 debe ser ["k", <kind>] '
          'decimal canónico 0-65535');
    }
    if (!kindsVistos.add(tag[1])) {
      return _invalido('tag k repetido en 31990 para el mismo kind');
    }
  }

  // latest/next: manifiesto de sitio 35128, uno de cada uno.
  for (final nombre in ['latest', 'next']) {
    final tags = _tags(evento, nombre);
    if (tags.length > 1) {
      return _invalido('tag $nombre duplicado en 31990');
    }
    if (tags.isEmpty) continue;
    final tag = tags.single;
    final coord = tag.length >= 2 ? _parsearCoordenada(tag[1]) : null;
    if (tag.length < 2 ||
        tag.length > 3 ||
        coord == null ||
        coord.kind != kindManifiestoSitio ||
        coord.d.isEmpty ||
        (tag.length == 3 && !_esHint(tag[2]))) {
      return _invalido('tag $nombre de 31990 debe ser '
          '["$nombre", "35128:pubkey:d", <relay hint ws(s) '
          'opcional>]');
    }
  }

  // Plantillas por plataforma conocida, a lo sumo una por
  // plataforma+entidad (sin entidad = genérica).
  final plantillas = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || !_plataformasConocidas.contains(tag[0])) continue;
    final plataforma = tag[0];
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_plantillaValida(plataforma, tag[1]) ||
        (tag.length == 3 && !_entidad.hasMatch(tag[2]))) {
      return _invalido('tag $plataforma de 31990 debe ser '
          '["$plataforma", <plantilla de URL con <bech32>>, '
          '<entidad NIP-19 opcional>]');
    }
    final entidad = tag.length == 3 ? tag[2] : '';
    if (!plantillas.add('$plataforma|$entidad')) {
      return _invalido('tag $plataforma repetido en 31990 para '
          'la misma entidad');
    }
  }

  return _motivoContenidoFicha(evento);
}

/// null si no es 31989/31990 ni trae tag `client`, o si está
/// bien formado; motivo de rechazo si no.
///
/// Returns null when [evento] is neither 31989/31990 nor
/// carries a `client` tag, or when it is well formed;
/// otherwise the rejection reason.
String? motivoManejadorAppInvalido(Evento evento) {
  if (evento.kind != kindRecomendacionApp &&
      evento.kind != kindFichaApp &&
      !evento.tieneTag('client')) {
    return null;
  }
  final motivoClient = _motivoClient(evento);
  if (motivoClient != null) return motivoClient;
  if (evento.kind == kindRecomendacionApp) {
    return _motivoRecomendacion(evento);
  }
  if (evento.kind == kindFichaApp) return _motivoFicha(evento);
  return null;
}
