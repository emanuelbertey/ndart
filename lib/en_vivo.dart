/// NIP-53 actividades en vivo, parte relay: evento en vivo
/// kind 30311, espacio de reunión kind 30312 y sala kind
/// 30313 (los tres direccionables, identidad editable por
/// tag `d`), presencia en sala kind 10312 (reemplazable) y
/// mensaje de chat en vivo kind 1311 atado por tag `a` a la
/// coordenada de la actividad.
///
/// Acá se valida la forma conocida: `d` único no vacío en
/// los direccionables; únicos `title`/`summary`/`room`
/// no vacíos, `image` http(s), `streaming`/`recording`/
/// `service`/`endpoint` URL con host, `starts`/`ends`
/// timestamp unix con fin no anterior al inicio, `status`
/// planned/live/ended (30311) u open/closed además en
/// espacio/sala, conteos `current_participants`/
/// `total_participants` enteros sin que el actual supere
/// al total, tag `relays` con al menos un relay ws(s) sin
/// repetir, `pinned` id hex64 sin repetir y participantes
/// `p` con pubkey hex64 sin repetir, relay hint vacío o
/// ws(s), rol no vacío (Host/Speaker/Participant/
/// Moderator/Owner u otro) y prueba de acuerdo opcional
/// como firma hex128. En 30313 el `a` opcional apunta al
/// espacio padre 30312. El 1311 exige contenido y un solo
/// `a` a 30311/30312/30313; el 10312 un solo `a` a
/// 30311/30312/30313 y banderas `hand`/`publishing`/
/// `muted`/`onstage` 0/1 únicas si vienen.
///
/// Qué significa el estado, si la prueba de acuerdo es de
/// verdad del participante y si la presencia está vencida
/// lo decide el cliente: el relay valida forma, guarda
/// (reemplazo por autor+kind+`d`, o autor+kind en 10312,
/// ya lo resuelve SQLite) y difunde por `#a`/`#d`/`#p`/`#t`.
/// Tags desconocidos pasan.
///
/// NIP-53 live activities, relay side: live event kind
/// 30311, meeting space kind 30312 and room kind 30313
/// (all three addressable, editable identity by `d` tag),
/// room presence kind 10312 (replaceable) and live chat
/// message kind 1311 bound by an `a` tag to the activity
/// coordinate.
///
/// The known shape is validated here: a single non-empty
/// `d` on the addressable kinds; single non-empty
/// `title`/`summary`/`room`, http(s) `image`,
/// `streaming`/`recording`/`service`/`endpoint` as URLs
/// with a host, `starts`/`ends` unix timestamps with the
/// end not before the start, `status` planned/live/ended
/// (30311) plus open/closed on space/room,
/// `current_participants`/`total_participants` counts with
/// the current one not above the total, a `relays` tag
/// listing at least one ws(s) relay without repeats,
/// `pinned` hex64 ids without repeats and `p` participants
/// with a hex64 pubkey without repeats, an empty or ws(s)
/// relay hint, a non-empty role (Host/Speaker/Participant/
/// Moderator/Owner or another) and an optional agreement
/// proof as a hex128 signature. On 30313 the optional `a`
/// points at the parent 30312 space. Kind 1311 requires
/// content and a single `a` to 30311/30312/30313; kind
/// 10312 a single `a` to 30311/30312/30313 and unique 0/1
/// `hand`/`publishing`/`muted`/`onstage` flags when present.
///
/// What the status means, whether the agreement proof is
/// really the participant's and whether presence has
/// expired is for the client to decide: the relay
/// validates shape, stores (replacement by author+kind+`d`,
/// or author+kind on 10312, already resolved by SQLite)
/// and broadcasts by `#a`/`#d`/`#p`/`#t`. Unknown tags
/// pass through.
library;

import 'evento.dart';

const _direccionables = {30311, 30312, 30313};
const _actividades = {30311, 30312, 30313};
const _banderas = ['hand', 'publishing', 'muted', 'onstage'];

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex128 = RegExp(r'^[0-9a-f]{128}$');
final _entero = RegExp(r'^(0|[1-9][0-9]*)$');

bool _urlConHost(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

bool _relayValido(String valor) =>
    valor.isEmpty || _urlConHost(valor, {'ws', 'wss'});

/// Coordenada `kind:pubkey:d` con kind en [kinds]; el `d`
/// puede traer `:` adentro y puede ir vacío solo si el kind
/// no es direccionable, acá siempre es actividad con `d`.
bool _coordenadaValida(String valor, Set<int> kinds) {
  final partes = valor.split(':');
  if (partes.length < 3) return false;
  final kind = int.tryParse(partes[0]);
  return kind != null &&
      kinds.contains(kind) &&
      _hex64.hasMatch(partes[1]) &&
      partes.sublist(2).join(':').isNotEmpty;
}

/// null si no es NIP-53 o si está bien formado; motivo si no.
///
/// Returns null when [evento] is not a NIP-53 kind
/// (30311/30312/30313/10312/1311) or is well formed;
/// otherwise a short rejection reason for the relay to
/// send back. Only shape is checked, never what the
/// status or the participant agreement proof mean.
String? motivoEnVivoInvalido(Evento evento) {
  if (!_direccionables.contains(evento.kind) &&
      evento.kind != 10312 &&
      evento.kind != 1311) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-53)';

  // Tag único de texto no vacío; devuelve motivo o null.
  String? unicoTexto(String nombre) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return invalido('tag $nombre duplicado en actividad en vivo');
    }
    if (encontrados.isNotEmpty &&
        (encontrados.single.length != 2 ||
            encontrados.single[1].trim().isEmpty)) {
      return invalido('tag $nombre debe ser un solo valor no vacío');
    }
    return null;
  }

  // Tag `a` único a una actividad, con relay hint y marca
  // opcionales; obligatorio según [exigido].
  String? tagActividad({required bool exigido, Set<int>? kinds}) {
    final as = tags('a');
    if (as.isEmpty) {
      return exigido ? invalido('falta el tag a a la actividad en vivo') : null;
    }
    if (as.length > 1) {
      return invalido('más de un tag a en actividad en vivo');
    }
    final a = as.single;
    if (a.length < 2 ||
        a.length > 4 ||
        !_coordenadaValida(a[1], kinds ?? _actividades)) {
      return invalido('tag a debe ser coordenada '
          '30311/30312/30313:<pubkey hex64>:<d>');
    }
    if (a.length >= 3 && !_relayValido(a[2])) {
      return invalido('relay hint del tag a no es ws(s)');
    }
    if (a.length == 4 && a[3].trim().isEmpty) {
      return invalido('marca del tag a vacía');
    }
    return null;
  }

  if (evento.kind == 1311) {
    if (evento.content.trim().isEmpty) {
      return invalido('mensaje de chat en vivo sin contenido');
    }
    final motivoA = tagActividad(exigido: true);
    if (motivoA != null) return motivoA;
    // Menciones y respuesta opcionales, con su forma.
    for (final tag in tags('p')) {
      if (tag.length < 2 ||
          tag.length > 3 ||
          !_hex64.hasMatch(tag[1]) ||
          (tag.length == 3 && !_relayValido(tag[2]))) {
        return invalido('mención p de chat en vivo debe ser '
            'pubkey hex64 con relay hint opcional');
      }
    }
    for (final tag in tags('e')) {
      if (tag.length < 2 ||
          tag.length > 4 ||
          !_hex64.hasMatch(tag[1]) ||
          (tag.length >= 3 && !_relayValido(tag[2]))) {
        return invalido('respuesta e de chat en vivo debe ser '
            'id hex64 con relay hint opcional');
      }
    }
    return null;
  }

  if (evento.kind == 10312) {
    final motivoA = tagActividad(exigido: true);
    if (motivoA != null) return motivoA;
    for (final nombre in _banderas) {
      final encontrados = tags(nombre);
      if (encontrados.length > 1 ||
          (encontrados.isNotEmpty &&
              (encontrados.single.length != 2 ||
                  (encontrados.single[1] != '0' &&
                      encontrados.single[1] != '1')))) {
        return invalido('bandera $nombre de presencia debe ser '
            'un solo tag 0/1');
      }
    }
    return null;
  }

  // Direccionables 30311/30312/30313.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
    return invalido('actividad en vivo exige exactamente un '
        'tag d no vacío');
  }
  for (final nombre in ['title', 'summary', 'room']) {
    final motivo = unicoTexto(nombre);
    if (motivo != null) return motivo;
  }
  for (final nombre in [
    'image',
    'streaming',
    'recording',
    'service',
    'endpoint'
  ]) {
    final motivo = unicoTexto(nombre);
    if (motivo != null) return motivo;
    final encontrados = tags(nombre);
    if (encontrados.isEmpty) continue;
    final esquemas =
        nombre == 'image' ? {'http', 'https'} : {'http', 'https', 'ws', 'wss'};
    if (!_urlConHost(encontrados.single[1], esquemas)) {
      return invalido('tag $nombre no es URL válida con host');
    }
  }

  int? starts;
  int? ends;
  for (final nombre in ['starts', 'ends']) {
    final motivo = unicoTexto(nombre);
    if (motivo != null) return motivo;
    final encontrados = tags(nombre);
    if (encontrados.isEmpty) continue;
    if (!_entero.hasMatch(encontrados.single[1])) {
      return invalido('tag $nombre debe ser timestamp unix '
          'en segundos');
    }
    final valor = int.parse(encontrados.single[1]);
    if (nombre == 'starts') {
      starts = valor;
    } else {
      ends = valor;
    }
  }
  if (starts != null && ends != null && ends < starts) {
    return invalido('ends anterior a starts en actividad en vivo');
  }

  final motivoStatus = unicoTexto('status');
  if (motivoStatus != null) return motivoStatus;
  final status = tags('status');
  if (status.isNotEmpty) {
    final validos = evento.kind == 30311
        ? {'planned', 'live', 'ended'}
        : {'planned', 'live', 'ended', 'open', 'closed'};
    if (!validos.contains(status.single[1])) {
      return invalido('status de actividad en vivo no válido: '
          '${status.single[1]}');
    }
  }

  int? actuales;
  int? totales;
  for (final nombre in ['current_participants', 'total_participants']) {
    final motivo = unicoTexto(nombre);
    if (motivo != null) return motivo;
    final encontrados = tags(nombre);
    if (encontrados.isEmpty) continue;
    if (!_entero.hasMatch(encontrados.single[1])) {
      return invalido('tag $nombre debe ser un entero no negativo');
    }
    final valor = int.parse(encontrados.single[1]);
    if (nombre == 'current_participants') {
      actuales = valor;
    } else {
      totales = valor;
    }
  }
  if (actuales != null && totales != null && actuales > totales) {
    return invalido('current_participants supera a '
        'total_participants');
  }

  final relaysTags = tags('relays');
  if (relaysTags.length > 1) {
    return invalido('tag relays duplicado en actividad en vivo');
  }
  if (relaysTags.isNotEmpty) {
    final relays = relaysTags.single.sublist(1);
    if (relays.isEmpty ||
        relays.any((r) => !_urlConHost(r, {'ws', 'wss'})) ||
        relays.toSet().length != relays.length) {
      return invalido('tag relays debe listar relays ws(s) '
          'sin repetir');
    }
  }

  final fijados = <String>{};
  for (final tag in tags('pinned')) {
    if (tag.length != 2 || !_hex64.hasMatch(tag[1])) {
      return invalido('tag pinned debe ser id hex64');
    }
    if (!fijados.add(tag[1])) {
      return invalido('tag pinned repetido');
    }
  }

  final participantes = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 4 ||
        tag.length > 5 ||
        !_hex64.hasMatch(tag[1]) ||
        !_relayValido(tag[2]) ||
        tag[3].trim().isEmpty ||
        (tag.length == 5 && !_hex128.hasMatch(tag[4]))) {
      return invalido('participante p debe ser pubkey hex64, '
          'relay hint vacío o ws(s), rol no vacío y prueba '
          'opcional firma hex128');
    }
    if (!participantes.add(tag[1])) {
      return invalido('participante p repetido en actividad '
          'en vivo');
    }
  }

  // La sala 30313 cuelga de su espacio 30312 si trae `a`;
  // en 30311/30312 un `a` presente también debe apuntar a
  // una actividad con forma de coordenada.
  return tagActividad(
      exigido: false, kinds: evento.kind == 30313 ? {30312} : null);
}
