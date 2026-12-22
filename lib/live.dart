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

import 'event.dart';

const _addressableKinds = {30311, 30312, 30313};
const _activityKinds = {30311, 30312, 30313};
const _flags = ['hand', 'publishing', 'muted', 'onstage'];

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex128 = RegExp(r'^[0-9a-f]{128}$');
final _integer = RegExp(r'^(0|[1-9][0-9]*)$');

bool _urlWithHost(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

bool _isValidRelay(String value) =>
    value.isEmpty || _urlWithHost(value, {'ws', 'wss'});

/// `kind:pubkey:d` coordinate with kind in [kinds]; the `d`
/// may contain `:` and may be empty only when the kind is
/// not addressable; here it is always an activity with `d`.
bool _isValidCoordinate(String value, Set<int> kinds) {
  final parts = value.split(':');
  if (parts.length < 3) return false;
  final kind = int.tryParse(parts[0]);
  return kind != null &&
      kinds.contains(kind) &&
      _hex64.hasMatch(parts[1]) &&
      parts.sublist(2).join(':').isNotEmpty;
}

/// Returns null when [event] is not a NIP-53 kind
/// (30311/30312/30313/10312/1311) or is well formed;
/// otherwise a short rejection reason for the relay to
/// send back. Only shape is checked, never what the
/// status or the participant agreement proof mean.
String? invalidLiveReason(Event event) {
  if (!_addressableKinds.contains(event.kind) &&
      event.kind != 10312 &&
      event.kind != 1311) {
    return null;
  }
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-53)';

  // Single non-empty text tag; returns the reason or null.
  String? singleText(String name) {
    final found = tags(name);
    if (found.length > 1) {
      return invalid('tag $name duplicado en actividad en vivo');
    }
    if (found.isNotEmpty &&
        (found.single.length != 2 || found.single[1].trim().isEmpty)) {
      return invalid('tag $name debe ser un solo valor no vacío');
    }
    return null;
  }

  // Single `a` tag to an activity, with optional relay hint
  // and mark; required depending on [required].
  String? activityTag({required bool required, Set<int>? kinds}) {
    final as = tags('a');
    if (as.isEmpty) {
      return required ? invalid('falta el tag a a la actividad en vivo') : null;
    }
    if (as.length > 1) {
      return invalid('más de un tag a en actividad en vivo');
    }
    final a = as.single;
    if (a.length < 2 ||
        a.length > 4 ||
        !_isValidCoordinate(a[1], kinds ?? _activityKinds)) {
      return invalid(
        'tag a debe ser coordenada '
        '30311/30312/30313:<pubkey hex64>:<d>',
      );
    }
    if (a.length >= 3 && !_isValidRelay(a[2])) {
      return invalid('relay hint del tag a no es ws(s)');
    }
    if (a.length == 4 && a[3].trim().isEmpty) {
      return invalid('marca del tag a vacía');
    }
    return null;
  }

  if (event.kind == 1311) {
    if (event.content.trim().isEmpty) {
      return invalid('mensaje de chat en vivo sin contenido');
    }
    final aReason = activityTag(required: true);
    if (aReason != null) return aReason;
    // Optional mentions and reply, with their shape.
    for (final tag in tags('p')) {
      if (tag.length < 2 ||
          tag.length > 3 ||
          !_hex64.hasMatch(tag[1]) ||
          (tag.length == 3 && !_isValidRelay(tag[2]))) {
        return invalid(
          'mención p de chat en vivo debe ser '
          'pubkey hex64 con relay hint opcional',
        );
      }
    }
    for (final tag in tags('e')) {
      if (tag.length < 2 ||
          tag.length > 4 ||
          !_hex64.hasMatch(tag[1]) ||
          (tag.length >= 3 && !_isValidRelay(tag[2]))) {
        return invalid(
          'respuesta e de chat en vivo debe ser '
          'id hex64 con relay hint opcional',
        );
      }
    }
    return null;
  }

  if (event.kind == 10312) {
    final aReason = activityTag(required: true);
    if (aReason != null) return aReason;
    for (final name in _flags) {
      final found = tags(name);
      if (found.length > 1 ||
          (found.isNotEmpty &&
              (found.single.length != 2 ||
                  (found.single[1] != '0' && found.single[1] != '1')))) {
        return invalid(
          'bandera $name de presencia debe ser '
          'un solo tag 0/1',
        );
      }
    }
    return null;
  }

  // Addressable kinds 30311/30312/30313.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
    return invalid(
      'actividad en vivo exige exactamente un '
      'tag d no vacío',
    );
  }
  for (final name in ['title', 'summary', 'room']) {
    final reason = singleText(name);
    if (reason != null) return reason;
  }
  for (final name in [
    'image',
    'streaming',
    'recording',
    'service',
    'endpoint',
  ]) {
    final reason = singleText(name);
    if (reason != null) return reason;
    final found = tags(name);
    if (found.isEmpty) continue;
    final schemes = name == 'image'
        ? {'http', 'https'}
        : {'http', 'https', 'ws', 'wss'};
    if (!_urlWithHost(found.single[1], schemes)) {
      return invalid('tag $name no es URL válida con host');
    }
  }

  int? starts;
  int? ends;
  for (final name in ['starts', 'ends']) {
    final reason = singleText(name);
    if (reason != null) return reason;
    final found = tags(name);
    if (found.isEmpty) continue;
    if (!_integer.hasMatch(found.single[1])) {
      return invalid(
        'tag $name debe ser timestamp unix '
        'en segundos',
      );
    }
    final value = int.parse(found.single[1]);
    if (name == 'starts') {
      starts = value;
    } else {
      ends = value;
    }
  }
  if (starts != null && ends != null && ends < starts) {
    return invalid('ends anterior a starts en actividad en vivo');
  }

  final statusReason = singleText('status');
  if (statusReason != null) return statusReason;
  final status = tags('status');
  if (status.isNotEmpty) {
    final validValues = event.kind == 30311
        ? {'planned', 'live', 'ended'}
        : {'planned', 'live', 'ended', 'open', 'closed'};
    if (!validValues.contains(status.single[1])) {
      return invalid(
        'status de actividad en vivo no válido: '
        '${status.single[1]}',
      );
    }
  }

  int? current;
  int? total;
  for (final name in ['current_participants', 'total_participants']) {
    final reason = singleText(name);
    if (reason != null) return reason;
    final found = tags(name);
    if (found.isEmpty) continue;
    if (!_integer.hasMatch(found.single[1])) {
      return invalid('tag $name debe ser un entero no negativo');
    }
    final value = int.parse(found.single[1]);
    if (name == 'current_participants') {
      current = value;
    } else {
      total = value;
    }
  }
  if (current != null && total != null && current > total) {
    return invalid(
      'current_participants supera a '
      'total_participants',
    );
  }

  final relaysTags = tags('relays');
  if (relaysTags.length > 1) {
    return invalid('tag relays duplicado en actividad en vivo');
  }
  if (relaysTags.isNotEmpty) {
    final relays = relaysTags.single.sublist(1);
    if (relays.isEmpty ||
        relays.any((r) => !_urlWithHost(r, {'ws', 'wss'})) ||
        relays.toSet().length != relays.length) {
      return invalid(
        'tag relays debe listar relays ws(s) '
        'sin repetir',
      );
    }
  }

  final pinnedSeen = <String>{};
  for (final tag in tags('pinned')) {
    if (tag.length != 2 || !_hex64.hasMatch(tag[1])) {
      return invalid('tag pinned debe ser id hex64');
    }
    if (!pinnedSeen.add(tag[1])) {
      return invalid('tag pinned repetido');
    }
  }

  final participants = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 4 ||
        tag.length > 5 ||
        !_hex64.hasMatch(tag[1]) ||
        !_isValidRelay(tag[2]) ||
        tag[3].trim().isEmpty ||
        (tag.length == 5 && !_hex128.hasMatch(tag[4]))) {
      return invalid(
        'participante p debe ser pubkey hex64, '
        'relay hint vacío o ws(s), rol no vacío y prueba '
        'opcional firma hex128',
      );
    }
    if (!participants.add(tag[1])) {
      return invalid(
        'participante p repetido en actividad '
        'en vivo',
      );
    }
  }

  // Room 30313 hangs off its parent 30312 space when it
  // carries `a`; on 30311/30312 a present `a` must also
  // point at an activity in coordinate shape.
  return activityTag(
    required: false,
    kinds: event.kind == 30313 ? {30312} : null,
  );
}
