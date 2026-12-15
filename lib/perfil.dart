/// NIP-24, parte relay: campos extra de metadata kind 0 y tags
/// genéricos `t`/`r`.
///
/// Kind 0: el content es el JSON stringificado del perfil
/// (NIP-01); acá se exige que sea un objeto JSON y que los
/// campos conocidos tengan el tipo que manda la spec:
/// `display_name`/`website`/`banner`/`bot`/`birthday` de
/// NIP-24 más los base `name`/`about`/`picture`/`nip05`/
/// `lud16`/`lud06`. `website`/`banner`/`picture` no vacíos
/// deben ser URL http(s), `bot` booleano y `birthday` objeto
/// {year?, month?, day?} con enteros en rango y fecha real
/// si vienen los tres. Los campos deprecados `displayName`/
/// `username` se aceptan si son string: la spec dice que el
/// cliente los ignore/remueva, y el relay no puede reescribir
/// un evento firmado. Campos desconocidos pasan: otras NIP
/// agregan los suyos y rechazarlos rompería perfiles válidos.
///
/// Tags genéricos (cuando otra NIP no les da otro sentido):
/// `t` hashtag MUST minúscula (sin espacios ni vacío) en
/// cualquier kind — salvo kind 2003, donde NIP-35 define `t`
/// como categoría y sugiere `HD`/`UHD` en mayúscula, ya
/// validada en torrent.dart, y los kinds git de NIP-34, donde
/// `t` es etiqueta libre del repo/PR/issue —, y `r` URL web
/// http(s) — salvo kind 30315,
/// donde NIP-38 define `r` como enlace URI cualquiera
/// (p. ej. `spotify:...`) y ya lo valida estado.dart, kind
/// 9802, donde NIP-84 define `r` como URL o texto libre de
/// la fuente y ya lo valida destacado.dart, los kinds git
/// de NIP-34, donde `r` es id de commit (git.dart), y kind
/// 10067, donde NIP-82 define `r` como relay ws(s) del
/// catálogo de apps (software.dart) y kind 37516, donde
/// NIP-CC define `r` como relay preferido ws(s) del tesoro
/// (geocaching.dart).
/// `i` (NIP-73) y `title` (51/52/53/99) no se tocan acá:
/// son de esas NIP. El kind 3 deprecado de NIP-24 ya lo
/// valida contactos.dart (NIP-02).
///
/// NIP-24, relay side: extra kind 0 metadata fields and the
/// generic `t`/`r` tags.
///
/// Kind 0: the content is the stringified JSON profile
/// (NIP-01); here it must be a JSON object and the known
/// fields must have the type the spec requires:
/// `display_name`/`website`/`banner`/`bot`/`birthday` from
/// NIP-24 plus the base `name`/`about`/`picture`/`nip05`/
/// `lud16`/`lud06`. Non-empty `website`/`banner`/`picture`
/// must be http(s) URLs, `bot` must be a boolean and
/// `birthday` an object with optional `year`, `month` and
/// `day` integer fields in range, forming a real date when
/// all three are present. The deprecated `displayName`/
/// `username` fields are accepted when they are strings:
/// the spec says clients ignore/remove them, and the relay
/// cannot rewrite a signed event. Unknown fields pass
/// through: other NIPs add their own and rejecting them
/// would break valid profiles.
///
/// Generic tags (when another NIP does not give them a
/// different meaning): `t` is a hashtag that MUST be
/// lowercase (no spaces, not empty) in any kind — except
/// kind 2003, where NIP-35 defines `t` as a category and
/// suggests uppercase `HD`/`UHD`, already validated in
/// torrent.dart, kind 30382, where NIP-85 uses `t` as a
/// free-form assertion topic, and the NIP-34 git kinds,
/// where `t` is a free repo/PR/issue label — and `r` is an
/// http(s) web URL — except kind 10002 (relay list), kind
/// 30315, where NIP-38 defines `r` as any URI link (for
/// example `spotify:...`) and estado.dart already validates
/// it, kind 9802, where NIP-84 defines `r` as a URL or
/// free source text and destacado.dart already validates
/// it, the NIP-34 git kinds, where `r` is a commit id
/// (git.dart), kind 10067, where NIP-82 defines `r` as a
/// ws(s) relay of the app catalog (software.dart), and kind
/// 37516, where NIP-CC defines `r` as the treasure's
/// preferred ws(s) relay (geocaching.dart).
/// `i` (NIP-73) and `title` (51/52/53/99) are not handled
/// here: they belong to those NIPs. The deprecated NIP-24
/// kind 3 is already validated by contactos.dart (NIP-02).
library;


import 'evento.dart';
import 'git.dart';
import 'limites.dart';

/// Compilado una vez: crear el RegExp por tag `t` costaba
/// más que el resto de la cadena de validación de una nota
/// típica (banco/bench_cadena_validacion.dart).
///
/// Compiled once: building the RegExp for every `t` tag
/// cost more than the rest of the validation chain for a
/// typical note (banco/bench_cadena_validacion.dart).
final _espacios = RegExp(r'\s');

const _camposTexto = {
  'name',
  'display_name',
  'displayName', // deprecado, ver arriba
  'username', // deprecado, ver arriba
  'about',
  'picture',
  'website',
  'banner',
  'nip05',
  'lud16',
  'lud06',
};

const _camposUrl = {'picture', 'website', 'banner'};

bool _urlWebValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// null si el evento está bien formado según NIP-24.
///
/// Returns null when [evento] is well formed under NIP-24,
/// or a human-readable rejection reason otherwise. Kind 0
/// events get their metadata JSON checked; every kind gets
/// its generic `t` hashtag and `r` web-URL tags checked,
/// except the kinds where another NIP gives those tags a
/// different meaning (see the library documentation).
String? motivoPerfilInvalido(Evento evento) {
  if (evento.kind == 0) {
    final motivo = _motivoKind0(evento);
    if (motivo != null) return motivo;
  } else if (!evento.tieneTag('t') && !evento.tieneTag('r')) {
    return null;
  }
  for (final t in evento.tags) {
    if (t.isEmpty) continue;
    // 30382: t es tema común de la aserción NIP-85 (string
    // libre), ya validado en aserciones.dart.
    // 30382: t is the common topic of the NIP-85 assertion
    // (free-form string), already validated in
    // aserciones.dart.
    if (t[0] == 't' &&
        evento.kind != 2003 &&
        evento.kind != 30382 &&
        !esKindGit(evento.kind)) {
      if (t.length < 2 ||
          t[1].isEmpty ||
          t[1] != t[1].toLowerCase() ||
          t[1].contains(_espacios)) {
        return 'invalid: tag t debe ser hashtag en minúsculas, '
            'sin espacios (NIP-24)';
      }
    }
    if (t[0] == 'r' &&
        evento.kind != 10002 &&
        evento.kind != 10067 &&
        evento.kind != 37516 &&
        evento.kind != 30315 &&
        evento.kind != 9802 &&
        !esKindGit(evento.kind)) {
      if (t.length < 2 || !_urlWebValida(t[1])) {
        return 'invalid: tag r debe ser URL web http(s) '
            '(NIP-24)';
      }
    }
  }
  return null;
}

String? _motivoKind0(Evento evento) {
  Object? datos;
  try {
    datos = jsonDecodeAcotado(evento.content);
  } catch (_) {
    return 'invalid: metadata kind 0 no es JSON (NIP-24)';
  }
  if (datos is! Map<String, dynamic>) {
    return 'invalid: metadata kind 0 debe ser un objeto JSON '
        '(NIP-24)';
  }
  for (final campo in _camposTexto) {
    final valor = datos[campo];
    if (valor == null) continue;
    if (valor is! String) {
      return 'invalid: campo $campo de metadata kind 0 debe '
          'ser string (NIP-24)';
    }
    if (_camposUrl.contains(campo) &&
        valor.isNotEmpty &&
        !_urlWebValida(valor)) {
      return 'invalid: campo $campo de metadata kind 0 no es '
          'URL http(s) (NIP-24)';
    }
  }
  final bot = datos['bot'];
  if (bot != null && bot is! bool) {
    return 'invalid: campo bot de metadata kind 0 debe ser '
        'booleano (NIP-24)';
  }
  final cumple = datos['birthday'];
  if (cumple != null) {
    if (cumple is! Map<String, dynamic>) {
      return 'invalid: campo birthday de metadata kind 0 debe '
          'ser objeto {year, month, day} (NIP-24)';
    }
    for (final clave in cumple.keys) {
      if (!const {'year', 'month', 'day'}.contains(clave)) {
        return 'invalid: birthday con clave desconocida '
            '"$clave", solo year/month/day (NIP-24)';
      }
    }
    int? parte(String clave, int minimo, int maximo) {
      final valor = cumple[clave];
      if (valor == null) return null;
      // JSON puede traer 1990.0: vale si es entero exacto.
      // JSON may carry 1990.0: fine if it is an exact integer.
      if (valor is! num || valor != valor.roundToDouble()) {
        return -1;
      }
      final entero = valor.toInt();
      return entero >= minimo && entero <= maximo ? entero : -1;
    }

    final anio = parte('year', 0, 9999);
    final mes = parte('month', 1, 12);
    final dia = parte('day', 1, 31);
    if (anio == -1 || mes == -1 || dia == -1) {
      return 'invalid: birthday fuera de rango, year 0-9999, '
          'month 1-12, day 1-31 enteros (NIP-24)';
    }
    if (anio != null && mes != null && dia != null) {
      final fecha = DateTime.utc(anio, mes, dia);
      if (fecha.year != anio || fecha.month != mes || fecha.day != dia) {
        return 'invalid: birthday no es una fecha real (NIP-24)';
      }
    }
  }
  return null;
}
