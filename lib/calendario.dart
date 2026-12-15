/// NIP-52 eventos de calendario, parte relay: evento por fecha
/// kind 31922 (todo el día, `start`/`end` ISO YYYY-MM-DD, end
/// exclusivo), evento por hora kind 31923 (`start`/`end` unix,
/// end exclusivo, `start_tzid`/`end_tzid` IANA y tag `D` de
/// granularidad día para consultar por `#D`), calendario kind
/// 31924 (colección con tags `a` a 31922/31923; un evento puede
/// pedir entrar a un calendario con un `a` a 31924) y RSVP kind
/// 31925 (`a` al evento, `status` accepted/declined/tentative,
/// `fb` free/busy opcional). Los cuatro son direccionables: el
/// reemplazo por autor+kind+`d` y los filtros `#d`/`#D`/`#a`/
/// `#p`/`#t`/`#g` ya los resuelven NIP-01/SQLite.
///
/// El relay valida la forma y guarda/difunde; no decide quién
/// puede asistir ni qué pasa si el evento cambia tras un RSVP
/// (la spec lo deja al cliente/organizador), ni exige que el
/// evento referenciado por un calendario/RSVP esté en este
/// relay: puede llegar después o vivir en otro. El tag `name`
/// deprecado se acepta si falta `title` (clientes viejos lo
/// siguen escribiendo; la spec manda leerlo en ese caso).
///
/// NIP-52 calendar events, relay side: date-based event
/// kind 31922 (all day, `start`/`end` as ISO YYYY-MM-DD,
/// `end` exclusive), time-based event kind 31923
/// (`start`/`end` as unix timestamps, `end` exclusive,
/// `start_tzid`/`end_tzid` IANA identifiers and a `D`
/// day-granularity tag for `#D` queries), calendar
/// kind 31924 (a collection with `a` tags pointing at
/// 31922/31923 events; an event can ask to join a calendar
/// with an `a` tag to 31924) and RSVP kind 31925 (`a` to
/// the event, `status` accepted/declined/tentative,
/// optional `fb` free/busy). All four are addressable:
/// replacement by author+kind+`d` and the `#d`/`#D`/`#a`/
/// `#p`/`#t`/`#g` filters are already handled by
/// NIP-01/SQLite.
///
/// The relay validates the shape and stores/forwards; it
/// does not decide who may attend or what happens if the
/// event changes after an RSVP (the spec leaves that to
/// the client/organizer), nor does it require the event
/// referenced by a calendar/RSVP to exist on this relay:
/// it may arrive later or live on another one. The
/// deprecated `name` tag is accepted when `title` is
/// missing (old clients still write it; the spec says to
/// read it in that case).
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _fecha = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
final _unix = RegExp(r'^\d+$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _tzid = RegExp(r'^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$');

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _urlHttpValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Coordenada `kind:pubkey:d` con kind en [kinds] y `d` no vacío
/// (puede contener ':'), o null si no es coordenada de esos kinds.
/// Devuelve la pubkey de la coordenada.
String? _pubkeyCoordenada(String valor, Set<int> kinds) {
  final i1 = valor.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = valor.indexOf(':', i1 + 1);
  if (i2 < 0 || i2 == valor.length - 1) return null;
  final kind = int.tryParse(valor.substring(0, i1));
  if (kind == null || !kinds.contains(kind)) return null;
  final pubkey = valor.substring(i1 + 1, i2);
  return _hex64.hasMatch(pubkey) ? pubkey : null;
}

/// null si no es de calendario o si está bien formado.
///
/// Returns why [evento] is an invalid NIP-52 calendar
/// event, or null when it is not a calendar kind
/// (31922/31923/31924/31925) or when it is well formed.
/// The returned text is the rejection reason sent back
/// to the client; it names the broken tag and rule.
String? motivoCalendarioInvalido(Evento evento) {
  switch (evento.kind) {
    case 31922:
      return _motivoEvento(evento, porFecha: true);
    case 31923:
      return _motivoEvento(evento, porFecha: false);
    case 31924:
      return _motivoCalendario(evento);
    case 31925:
      return _motivoRsvp(evento);
    default:
      return null;
  }
}

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Exactamente un tag [nombre] con valor no vacío; motivo si no.
String? _unicoRequerido(Evento evento, String nombre) {
  final encontrados = _tags(evento, nombre);
  if (encontrados.length != 1 ||
      encontrados.single.length < 2 ||
      encontrados.single[1].trim().isEmpty) {
    return 'invalid: kind ${evento.kind} exige exactamente un '
        'tag $nombre no vacío (NIP-52)';
  }
  return null;
}

/// A lo sumo un tag [nombre]; si viene, valor no vacío.
String? _unicoOpcional(Evento evento, String nombre) {
  final encontrados = _tags(evento, nombre);
  if (encontrados.length > 1 ||
      (encontrados.isNotEmpty &&
          (encontrados.single.length < 2 ||
              encontrados.single[1].trim().isEmpty))) {
    return 'invalid: tag $nombre duplicado o vacío en kind '
        '${evento.kind} (NIP-52)';
  }
  return null;
}

/// `title` requerido, con `name` deprecado como único respaldo.
String? _motivoTitulo(Evento evento) {
  final motivoTitle = _unicoOpcional(evento, 'title');
  if (motivoTitle != null) return motivoTitle;
  final motivoName = _unicoOpcional(evento, 'name');
  if (motivoName != null) return motivoName;
  if (_tags(evento, 'title').isEmpty && _tags(evento, 'name').isEmpty) {
    return 'invalid: kind ${evento.kind} exige tag title '
        '(NIP-52)';
  }
  return null;
}

/// Tags `a` repetidos a coordenadas de [kinds], sin repetir
/// coordenada y con hint de relay ws(s) si viene.
String? _motivoReferenciasA(Evento evento, Set<int> kinds) {
  final vistas = <String>{};
  for (final t in _tags(evento, 'a')) {
    if (t.length < 2 || _pubkeyCoordenada(t[1], kinds) == null) {
      return 'invalid: tag a de kind ${evento.kind} debe ser '
          'coordenada ${kinds.join('/')}:pubkey:d (NIP-52)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_urlRelayValida(t[2])) {
      return 'invalid: relay hint del tag a de kind '
          '${evento.kind} no es ws(s) (NIP-52)';
    }
    if (!vistas.add(t[1])) {
      return 'invalid: tag a repetido en kind ${evento.kind} '
          '(NIP-52)';
    }
  }
  return null;
}

String? _motivoEvento(Evento evento, {required bool porFecha}) {
  var motivo = _unicoRequerido(evento, 'd') ?? _motivoTitulo(evento);
  if (motivo != null) return motivo;

  for (final nombre in ['summary', 'image', 'g']) {
    motivo = _unicoOpcional(evento, nombre);
    if (motivo != null) return motivo;
  }
  final imagen = _tags(evento, 'image');
  if (imagen.isNotEmpty && !_urlHttpValida(imagen.single[1])) {
    return 'invalid: tag image de evento de calendario no es '
        'URL http(s) (NIP-52)';
  }
  final geohash = _tags(evento, 'g');
  if (geohash.isNotEmpty && !_geohash.hasMatch(geohash.single[1])) {
    return 'invalid: tag g de evento de calendario no es '
        'geohash (NIP-52)';
  }
  for (final t in _tags(evento, 'location')) {
    if (t.length < 2 || t[1].trim().isEmpty) {
      return 'invalid: tag location vacío en evento de '
          'calendario (NIP-52)';
    }
  }
  for (final t in _tags(evento, 't')) {
    if (t.length < 2 || t[1].isEmpty || t[1].contains(RegExp(r'\s'))) {
      return 'invalid: tag t no es hashtag en evento de '
          'calendario (NIP-52)';
    }
  }
  for (final t in _tags(evento, 'r')) {
    if (t.length < 2 || !_urlHttpValida(t[1])) {
      return 'invalid: tag r de evento de calendario no es URL '
          'http(s) (NIP-52)';
    }
  }
  // Participantes: p hex64 sin repetir, hint ws(s) y rol libres.
  // Participants: unique hex64 p tags, ws(s) hint, free role.
  final participantes = <String>{};
  for (final t in _tags(evento, 'p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: participante p de evento de calendario '
          'no es pubkey hex64 (NIP-52)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_urlRelayValida(t[2])) {
      return 'invalid: relay hint del participante p no es '
          'ws(s) (NIP-52)';
    }
    if (!participantes.add(t[1])) {
      return 'invalid: participante p repetido en evento de '
          'calendario (NIP-52)';
    }
  }
  // Pedido de inclusión: a solo a calendarios 31924.
  // Inclusion request: a tags only to 31924 calendars.
  motivo = _motivoReferenciasA(evento, {31924});
  if (motivo != null) return motivo;

  return porFecha ? _motivoFechas(evento) : _motivoHoras(evento);
}

/// Fecha ISO real (mes/día existen, bisiesto incluido) o null.
bool _fechaReal(String valor) {
  final m = _fecha.firstMatch(valor);
  if (m == null) return false;
  final anio = int.parse(m[1]!);
  final mes = int.parse(m[2]!);
  final dia = int.parse(m[3]!);
  if (mes < 1 || mes > 12 || dia < 1) return false;
  final bisiesto = anio % 4 == 0 && (anio % 100 != 0 || anio % 400 == 0);
  const dias = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return dia <= dias[mes - 1] + (mes == 2 && bisiesto ? 1 : 0);
}

String? _motivoFechas(Evento evento) {
  final motivo =
      _unicoRequerido(evento, 'start') ?? _unicoOpcional(evento, 'end');
  if (motivo != null) return motivo;
  final start = _tags(evento, 'start').single[1];
  if (!_fechaReal(start)) {
    return 'invalid: start de kind 31922 debe ser fecha ISO '
        'YYYY-MM-DD real (NIP-52)';
  }
  final ends = _tags(evento, 'end');
  if (ends.isNotEmpty) {
    final end = ends.single[1];
    // ISO válido ordena lexicográficamente; end es exclusivo.
    // Valid ISO dates sort lexicographically; end is exclusive.
    if (!_fechaReal(end) || end.compareTo(start) <= 0) {
      return 'invalid: end de kind 31922 debe ser fecha ISO '
          'posterior a start, es exclusivo (NIP-52)';
    }
  }
  return null;
}

String? _motivoHoras(Evento evento) {
  var motivo = _unicoRequerido(evento, 'start') ??
      _unicoOpcional(evento, 'end') ??
      _unicoOpcional(evento, 'start_tzid') ??
      _unicoOpcional(evento, 'end_tzid');
  if (motivo != null) return motivo;
  for (final nombre in ['start_tzid', 'end_tzid']) {
    final tz = _tags(evento, nombre);
    if (tz.isNotEmpty && !_tzid.hasMatch(tz.single[1])) {
      return 'invalid: $nombre de kind 31923 no es identificador '
          'IANA (NIP-52)';
    }
  }
  final startTexto = _tags(evento, 'start').single[1];
  if (!_unix.hasMatch(startTexto)) {
    return 'invalid: start de kind 31923 debe ser timestamp '
        'unix en segundos (NIP-52)';
  }
  final start = int.parse(startTexto);
  int? end;
  final ends = _tags(evento, 'end');
  if (ends.isNotEmpty) {
    if (!_unix.hasMatch(ends.single[1])) {
      return 'invalid: end de kind 31923 debe ser timestamp '
          'unix en segundos (NIP-52)';
    }
    end = int.parse(ends.single[1]);
    if (end <= start) {
      return 'invalid: end de kind 31923 debe ser posterior a '
          'start, es exclusivo (NIP-52)';
    }
  }
  // D: día-granularidad floor(unix/86400) para consultar #D.
  // Debe cubrir el día de inicio y ningún D fuera del tramo
  // (se admite el día de end, que clientes incluyen al iterar
  // start..end); cubrir cada día intermedio es SHOULD de la
  // spec y en un evento de años serían miles de tags.
  final dias = _tags(evento, 'D');
  if (dias.isEmpty) {
    return 'invalid: kind 31923 exige tag D de día '
        '(NIP-52)';
  }
  final diaInicio = start ~/ 86400;
  final diaMaximo = (end ?? start) ~/ 86400;
  final vistos = <int>{};
  for (final t in dias) {
    final dia = t.length >= 2 && _unix.hasMatch(t[1]) ? int.parse(t[1]) : null;
    if (dia == null || dia < diaInicio || dia > diaMaximo) {
      return 'invalid: tag D de kind 31923 fuera del tramo '
          'start/end (NIP-52)';
    }
    if (!vistos.add(dia)) {
      return 'invalid: tag D repetido en kind 31923 (NIP-52)';
    }
  }
  if (!vistos.contains(diaInicio)) {
    return 'invalid: tag D de kind 31923 no cubre el día de '
        'start (NIP-52)';
  }
  return null;
}

String? _motivoCalendario(Evento evento) {
  final motivo = _unicoRequerido(evento, 'd') ??
      _motivoTitulo(evento) ??
      _unicoOpcional(evento, 'summary') ??
      _unicoOpcional(evento, 'description') ??
      _unicoOpcional(evento, 'image');
  if (motivo != null) return motivo;
  final imagen = _tags(evento, 'image');
  if (imagen.isNotEmpty && !_urlHttpValida(imagen.single[1])) {
    return 'invalid: tag image de calendario 31924 no es URL '
        'http(s) (NIP-52)';
  }
  // Colección: a solo a eventos 31922/31923.
  // Collection: a tags only to 31922/31923 events.
  return _motivoReferenciasA(evento, {31922, 31923});
}

String? _motivoRsvp(Evento evento) {
  final motivo = _unicoRequerido(evento, 'd') ??
      _unicoRequerido(evento, 'status') ??
      _unicoOpcional(evento, 'fb');
  if (motivo != null) return motivo;
  final status = _tags(evento, 'status').single[1];
  if (!const {'accepted', 'declined', 'tentative'}.contains(status)) {
    return 'invalid: status de RSVP 31925 debe ser accepted, '
        'declined o tentative (NIP-52)';
  }
  final fb = _tags(evento, 'fb');
  if (fb.isNotEmpty && !const {'free', 'busy'}.contains(fb.single[1])) {
    return 'invalid: fb de RSVP 31925 debe ser free o busy '
        '(NIP-52)';
  }
  // Con declined la spec manda omitir o ignorar fb: se acepta y
  // lo ignora el cliente, no se rechaza un RSVP legible.

  final referencias = _tags(evento, 'a');
  if (referencias.length != 1) {
    return 'invalid: RSVP 31925 exige exactamente un tag a al '
        'evento de calendario (NIP-52)';
  }
  final autorEvento = _pubkeyCoordenada(
      referencias.single.length >= 2 ? referencias.single[1] : '',
      {31922, 31923});
  if (autorEvento == null) {
    return 'invalid: tag a de RSVP 31925 debe ser coordenada '
        '31922/31923:pubkey:d (NIP-52)';
  }
  final a = referencias.single;
  if (a.length >= 3 && a[2].isNotEmpty && !_urlRelayValida(a[2])) {
    return 'invalid: relay hint del tag a de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }

  final es = _tags(evento, 'e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 || !_hex64.hasMatch(es.single[1])))) {
    return 'invalid: tag e de RSVP 31925 debe ser único y hex64 '
        '(NIP-52)';
  }
  if (es.isNotEmpty &&
      es.single.length >= 3 &&
      es.single[2].isNotEmpty &&
      !_urlRelayValida(es.single[2])) {
    return 'invalid: relay hint del tag e de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }

  // p opcional: el autor del evento respondido, el de la
  // coordenada a; otro p haría que el RSVP aparezca en las
  // consultas de alguien que no organizó nada.
  final ps = _tags(evento, 'p');
  if (ps.length > 1 ||
      (ps.isNotEmpty &&
          (ps.single.length < 2 || ps.single[1] != autorEvento))) {
    return 'invalid: tag p de RSVP 31925 debe ser único y el '
        'autor del evento de la coordenada a (NIP-52)';
  }
  if (ps.isNotEmpty &&
      ps.single.length >= 3 &&
      ps.single[2].isNotEmpty &&
      !_urlRelayValida(ps.single[2])) {
    return 'invalid: relay hint del tag p de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }
  return null;
}
