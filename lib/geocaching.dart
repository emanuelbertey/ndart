/// NIP-CC geocaching, relay side: the owner publishes the
/// addressable treasure kind 37516 (`d`, `name`, geohash
/// `g` tags of 3 to 9 characters forming a prefix chain so
/// clients can search by proximity with `#g`, difficulty
/// `D` and terrain `T` from 1 to 5, size `S`, optional
/// type `t` — types are defined by clients, the relay only
/// requires a lowercase token with no repeats, and
/// `archived` coexists with the type when the cache is
/// retired — modifiers `n`, `hint`, a single `mission`,
/// http(s) `image`, preferred ws(s) relays `r`, and a
/// `verification` public key used to prove physical
/// presence). Whoever finds it leaves the kind 7516 log
/// (one `a` to the treasure, optional `image` tags and,
/// when verified, the kind 7517 event embedded in the
/// `verification` tag); the kind 7517 proof is signed by
/// the verification key hidden at the spot (exact content
/// `Geocache verification for npub-of-the-finder` and a
/// composite `a` of `finder-hex:naddr-of-the-treasure`).
/// Did-not-find logs are NIP-22 kind 1111 comments on the
/// 37516 with a log `t` (`dnf`/`note`/`maintenance`, and
/// `archived` only from the owner), and the addressable
/// kind 37517 collections group treasures with ordered
/// `a` tags (`d`/`title`, a center `g` of 3 to 6
/// characters, and the spec's `theme`/`map`).
///
/// The relay validates the shape and the coherence it can
/// check without downloading anything: the 7517 embedded
/// in a 7516 must be a validly signed event, must name
/// the log's author as the finder, and its `naddr` must
/// point at the same treasure as the log's `a`; whether
/// the signature comes from the `verification` key
/// declared in the 37516 is for the reading client, which
/// is the one crossing the log against the listing (the
/// relay does not require the listing to be stored here).
/// `first-to-find` requires `verification` in the listing
/// and the winner tag `F` is only valid with that
/// modifier; unknown `n` modifiers pass (forward
/// compatibility, the spec says to ignore them) and so do
/// two of the same category (the client uses the first).
/// The minimum geohash precision when publishing (8+, 9+
/// for micro) is client guidance in the spec: the example
/// listing carries `g` from 3 characters and is accepted
/// all the same.
library;

import 'event.dart';
import 'nip19.dart';
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _noWhitespace = RegExp(r'^\S+$');
const _sizes = {'micro', 'small', 'regular', 'large', 'other'};
const _themes = {'adventure', 'mojave'};
const _maps = {'original', 'dark', 'satellite', 'adventure'};
const _commentLogs = {'dnf', 'note', 'maintenance', 'archived'};

bool _isValidUrl(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      schemes.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

String _invalid(String detail) => 'invalid: $detail (NIP-CC)';

/// Treasure coordinate `37516:<pubkey>:<d>` (37515 is the
/// earlier kind the spec still accepts in 37517
/// collections); returns (kind, author, d) or null.
(int, String, String)? _treasureCoordinate(String value) {
  final parts = value.split(':');
  if (parts.length < 3) return null;
  final kind = int.tryParse(parts[0]);
  if ((kind != 37516 && kind != 37515) || !_hex64.hasMatch(parts[1])) {
    return null;
  }
  final d = parts.sublist(2).join(':');
  if (d.isEmpty) return null;
  return (kind!, parts[1], d);
}

/// Single required or optional non-empty text tag with no
/// extra elements; the rejection reason otherwise.
String? _singleText(
  Event event,
  String name,
  String what, {
  required bool required,
}) {
  final found = _tags(event, name);
  if (found.isEmpty) {
    return required ? _invalid('$what exige un tag $name') : null;
  }
  if (found.length != 1 ||
      found.single.length != 2 ||
      found.single[1].trim().isEmpty) {
    return _invalid('$what exige a lo sumo un tag $name no vacío');
  }
  return null;
}

/// Geohash `g` tags in a prefix chain: each one is a
/// prefix of the longest, with no repeats and lengths
/// between [minimum] and [maximum]. No `g` at all is
/// allowed only when not required.
String? _geohashes(
  Event event,
  String what, {
  required bool required,
  required int minimum,
  required int maximum,
}) {
  final values = <String>{};
  for (final tag in _tags(event, 'g')) {
    if (tag.length != 2 ||
        tag[1].length < minimum ||
        tag[1].length > maximum ||
        !_geohash.hasMatch(tag[1])) {
      return _invalid(
        'tag g de $what debe ser geohash de $minimum a $maximum '
        'caracteres',
      );
    }
    if (!values.add(tag[1])) {
      return _invalid('tag g repetido en $what');
    }
  }
  if (values.isEmpty) {
    return required ? _invalid('$what exige al menos un tag g') : null;
  }
  final longest = values.reduce((a, b) => a.length >= b.length ? a : b);
  for (final value in values) {
    if (!longest.startsWith(value)) {
      return _invalid(
        'tags g de $what deben ser prefijos del geohash más largo',
      );
    }
  }
  return null;
}

/// Repeatable URLs with no repeats (`image` http(s), `r` ws(s)).
String? _urls(
  Event event,
  String name,
  String what,
  Set<String> schemes,
  String description,
) {
  final seen = <String>{};
  for (final tag in _tags(event, name)) {
    if (tag.length != 2 || !_isValidUrl(tag[1], schemes)) {
      return _invalid('tag $name de $what debe ser $description');
    }
    if (!seen.add(tag[1])) {
      return _invalid('tag $name repetido en $what');
    }
  }
  return null;
}

/// Why [event] is not a well-formed NIP-CC event, or null
/// when it is not a NIP-CC event at all (kinds 37516,
/// 7516, 7517 and 37517, plus kind 1111 logs on a
/// treasure) or when it is well formed. The returned
/// reason is ready to send back in an `OK`/`CLOSED`
/// message.
String? invalidGeocachingReason(Event event) {
  switch (event.kind) {
    case 37516:
      return _treasureReason(event);
    case 7516:
      return _foundLogReason(event);
    case 7517:
      return _verificationReason(event);
    case 37517:
      return _collectionReason(event);
    case 1111:
      return _commentLogReason(event);
    default:
      return null;
  }
}

String? _treasureReason(Event event) {
  const what = 'tesoro 37516';
  var reason =
      _singleText(event, 'd', what, required: true) ??
      _singleText(event, 'name', what, required: true) ??
      _geohashes(event, what, required: true, minimum: 3, maximum: 9);
  if (reason != null) return reason;
  for (final name in ['D', 'T']) {
    final found = _tags(event, name);
    if (found.length != 1 ||
        found.single.length != 2 ||
        !const {'1', '2', '3', '4', '5'}.contains(found.single[1])) {
      return _invalid('$what exige un tag $name entero de 1 a 5');
    }
  }
  final sizes = _tags(event, 'S');
  if (sizes.length != 1 ||
      sizes.single.length != 2 ||
      !_sizes.contains(sizes.single[1])) {
    return _invalid('$what exige un tag S micro/small/regular/large/other');
  }
  // Type `t`: defined by clients (traditional/multi/
  // mystery...), `archived` may coexist when retired;
  // a lowercase token with no repeats, like the NIP-24 hashtag.
  final types = <String>{};
  for (final tag in _tags(event, 't')) {
    if (tag.length != 2 ||
        tag[1].isEmpty ||
        tag[1] != tag[1].toLowerCase() ||
        !_noWhitespace.hasMatch(tag[1])) {
      return _invalid(
        'tag t de $what debe ser tipo en minúsculas '
        'sin blancos',
      );
    }
    if (!types.add(tag[1])) return _invalid('tag t repetido en $what');
  }
  // Modifiers `n`: unknown ones pass (the spec says to
  // ignore them) and so do two of the same category (the
  // client uses the first); only the token shape is checked.
  final modifiers = <String>{};
  for (final tag in _tags(event, 'n')) {
    if (tag.length != 2 || !_noWhitespace.hasMatch(tag[1])) {
      return _invalid('tag n de $what debe ser un modificador sin blancos');
    }
    if (!modifiers.add(tag[1])) {
      return _invalid('modificador n repetido en $what');
    }
  }
  reason =
      _singleText(event, 'hint', what, required: false) ??
      // `mission`: the spec forbids more than one (MUST NOT).
      _singleText(event, 'mission', what, required: false) ??
      _urls(event, 'image', what, const {'http', 'https'}, 'URL http(s)') ??
      _urls(event, 'r', what, const {'ws', 'wss'}, 'URL de relay ws(s)');
  if (reason != null) return reason;
  final verification = _tags(event, 'verification');
  if (verification.length > 1 ||
      (verification.isNotEmpty &&
          (verification.single.length != 2 ||
              !_hex64.hasMatch(verification.single[1])))) {
    return _invalid(
      'tag verification de $what debe ser una pubkey hex64 única',
    );
  }
  if (modifiers.contains('first-to-find') && verification.isEmpty) {
    return _invalid('tesoro 37516 first-to-find exige tag verification');
  }
  final winners = _tags(event, 'F');
  if (winners.length > 1 ||
      (winners.isNotEmpty &&
          (winners.single.length != 2 ||
              !_hex64.hasMatch(winners.single[1])))) {
    return _invalid('tag F de $what debe ser una pubkey hex64 única');
  }
  if (winners.isNotEmpty && !modifiers.contains('first-to-find')) {
    return _invalid(
      'tag F de $what solo vale con el modificador first-to-find',
    );
  }
  return null;
}

String? _foundLogReason(Event event) {
  const what = 'log encontrado 7516';
  final references = _tags(event, 'a');
  if (references.length != 1 ||
      references.single.length < 2 ||
      references.single.length > 3) {
    return _invalid('$what exige un tag a al tesoro');
  }
  final coordinate = _treasureCoordinate(references.single[1]);
  if (coordinate == null) {
    return _invalid('tag a de $what debe apuntar a 37516:<pubkey>:<d>');
  }
  if (references.single.length == 3 &&
      !_isValidUrl(references.single[2], const {'ws', 'wss'})) {
    return _invalid('hint de tag a en $what debe ser URL ws(s)');
  }
  final reason = _urls(event, 'image', what, const {
    'http',
    'https',
  }, 'URL http(s)');
  if (reason != null) return reason;
  final proofs = _tags(event, 'verification');
  if (proofs.isEmpty) return null;
  if (proofs.length != 1 || proofs.single.length != 2) {
    return _invalid('$what exige a lo sumo un tag verification');
  }
  // Embedded proof: a validly signed 7517 event, finder =
  // the log's author and naddr = the treasure in `a`.
  // Whether the signature comes from the key declared in
  // the listing is crossed by the reading client against
  // the 37516.
  Object? raw;
  try {
    raw = boundedJsonDecode(proofs.single[1]);
  } catch (_) {
    return _invalid('verification de $what no es JSON de evento 7517');
  }
  final embedded = Event.fromJson(raw);
  if (embedded == null || embedded.kind != 7517) {
    return _invalid('verification de $what debe embebir un evento 7517');
  }
  if (embedded.validate() != null) {
    return _invalid('evento 7517 embebido en $what no verifica id/firma');
  }
  final proofReason = _verificationReason(embedded);
  if (proofReason != null) return proofReason;
  final (finder, target) = _verificationParts(embedded)!;
  if (finder != event.pubkey) {
    return _invalid('finder del 7517 embebido no es el autor del log 7516');
  }
  if (target != coordinate) {
    return _invalid('naddr del 7517 embebido no apunta al tesoro del log 7516');
  }
  return null;
}

/// (finder hex, treasure coordinate) of a 7517 already
/// validated in shape, or null if the composite `a` does
/// not parse.
(String, (int, String, String))? _verificationParts(Event event) {
  final references = _tags(event, 'a');
  if (references.length != 1 || references.single.length != 2) {
    return null;
  }
  final value = references.single[1];
  final colon = value.indexOf(':');
  if (colon < 0) return null;
  final finder = value.substring(0, colon);
  if (!_hex64.hasMatch(finder)) return null;
  Nip19 target;
  try {
    target = decodeNip19(value.substring(colon + 1));
  } catch (_) {
    return null;
  }
  if (target.type != 'naddr' ||
      (target.kind != 37516 && target.kind != 37515) ||
      target.author == null ||
      target.special.isEmpty) {
    return null;
  }
  return (finder, (target.kind!, target.author!, target.special));
}

String? _verificationReason(Event event) {
  const what = 'verificación 7517';
  final parts = _verificationParts(event);
  if (parts == null) {
    return _invalid(
      '$what exige un tag a <finder hex64>:<naddr de tesoro 37516>',
    );
  }
  final expected = 'Geocache verification for ${encodeNpub(parts.$1)}';
  if (event.content != expected) {
    return _invalid('content de $what debe ser "$expected"');
  }
  return null;
}

String? _collectionReason(Event event) {
  const what = 'colección 37517';
  var reason =
      _singleText(event, 'd', what, required: true) ??
      _singleText(event, 'title', what, required: true) ??
      _singleText(event, 'description', what, required: false) ??
      _urls(event, 'image', what, const {'http', 'https'}, 'URL http(s)') ??
      _geohashes(event, what, required: false, minimum: 3, maximum: 6);
  if (reason != null) return reason;
  for (final (name, values) in [('theme', _themes), ('map', _maps)]) {
    final found = _tags(event, name);
    if (found.length > 1 ||
        (found.isNotEmpty &&
            (found.single.length != 2 || !values.contains(found.single[1])))) {
      return _invalid('tag $name de $what debe ser uno de ${values.join('/')}');
    }
  }
  final references = _tags(event, 'a');
  if (references.isEmpty) {
    return _invalid('$what exige al menos un tag a a un tesoro');
  }
  final seen = <String>{};
  for (final tag in references) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        _treasureCoordinate(tag[1]) == null) {
      return _invalid('tag a de $what debe apuntar a 37516:<pubkey>:<d>');
    }
    if (tag.length == 3 && !_isValidUrl(tag[2], const {'ws', 'wss'})) {
      return _invalid('hint de tag a en $what debe ser URL ws(s)');
    }
    if (!seen.add(tag[1])) {
      return _invalid('tesoro repetido en $what');
    }
  }
  return null;
}

/// Comment log 1111 on a treasure: the root/parent
/// structure is already validated by NIP-22; here only
/// the log `t` when the root `K` is the treasure. A 1111
/// about something else is not NIP-CC and is left alone.
String? _commentLogReason(Event event) {
  final roots = _tags(event, 'K');
  if (roots.length != 1 ||
      roots.single.length < 2 ||
      (roots.single[1] != '37516' && roots.single[1] != '37515')) {
    return null;
  }
  final types = _tags(event, 't');
  if (types.isEmpty) return null; // no t = general note
  if (types.length != 1 ||
      types.single.length != 2 ||
      !_commentLogs.contains(types.single[1])) {
    return _invalid(
      'log 1111 sobre tesoro exige un tag t '
      'dnf/note/maintenance/archived',
    );
  }
  if (types.single[1] == 'archived') {
    // Officially retiring is the treasure owner's call
    // (tag P, already crossed against coordinate A by NIP-22).
    final owners = _tags(event, 'P');
    if (!owners.any((t) => t.length >= 2 && t[1] == event.pubkey)) {
      return _invalid('log archived sobre tesoro solo lo publica su dueño');
    }
  }
  return null;
}
