/// NIP-37 drafts, relay side: encrypted storage of unsigned
/// events, for their author only.
///
/// Kind 31234 (addressable): the draft is an unsigned event
/// of another kind, JSON-stringified and NIP-44-encrypted to
/// the author's own pubkey in `content`; the `d` tag
/// identifies the draft (editing replaces it) and the
/// required `k` tag says which kind the draft is, so the
/// client can route it without decrypting. A NIP-40
/// `expiration` tag is recommended (90 days in the spec's
/// example) and is applied by expiration.dart. Empty
/// `content` signals a deleted draft: it is still accepted
/// (replacing the previous one with the same `d`) and is the
/// signal the author's other devices read. Plaintext
/// `content` is rejected: it would be the unencrypted draft.
///
/// Kind 1234 checkpoint: revision history of a 31234, bound
/// by a single `a` tag to the parent's
/// `31234:pubkey:d` coordinate -- the pubkey must be the
/// author's, since a checkpoint of someone else's draft
/// makes no sense and would leak that the draft exists --
/// with NIP-44 `content` like the parent. An optional `k`
/// tag has the same shape as in 31234.
///
/// Kind 10013 (replaceable): preferred relays for private
/// content. The list goes in private tags NIP-44-encrypted
/// in `content` (the spec makes this a MUST); a public
/// `relay` tag would leak exactly those private relays, so
/// it is rejected, and no public tags are allowed beyond
/// `-`, `nonce`, and `expiration`. Publishing it to the
/// author's write relays is the client's job (that is
/// NIP-65); here it is only stored and served.
///
/// Privacy (the spec's recommendation for private-storage
/// relays: NIP-42 AUTH, serving only whoever uploaded it):
/// all three kinds may only be published by their
/// authenticated author and are only served back to that
/// author in REQ, COUNT, negentropy, and live broadcast,
/// like NIP-78 app data. That is enforced by
/// event_handler, the req/count/neg handlers, and the SQL
/// gate in sqlite_store. The relay decrypts nothing: it
/// validates the shape of the NIP-44 v2 payload without
/// holding any keys.
library;

import 'event.dart';
import 'nip44.dart';
import 'relay_url.dart';

/// The private NIP-37 kinds: draft (31234), checkpoint
/// (1234), and private relay list (10013).
const kindsDraft = {31234, 1234, 10013};

/// Whether [kind] is one of the private NIP-37 kinds in
/// [kindsDraft].
bool isDraft(int kind) => kindsDraft.contains(kind);

/// Whether a filter explicitly asks for drafts. A filter
/// without kinds does not count: a broad REQ is not
/// rejected, the SQL gate just hides the drafts.
bool requestsDraft(Iterable<int>? kinds) => kinds != null && kinds.any(isDraft);

/// The value of a draft `k` tag, or -1 if it is not a
/// canonical integer from 0 to 65535 (the
/// `^(0|[1-9]\d*)$` RegExp plus `int.parse` this replaces;
/// `\d` is ASCII-only in Dart RegExps). At 19+ digits the
/// old `int.parse` could overflow, and it still runs there
/// so the same FormatException propagates.
int _draftKindValue(String value) {
  if (value.isEmpty) return -1;
  final first = value.codeUnitAt(0);
  if (first == 0x30) return value.length == 1 ? 0 : -1; // "0"
  if (first < 0x31 || first > 0x39) return -1;
  var result = first - 0x30;
  for (var i = 1; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return -1;
    if (result <= 65535) result = result * 10 + (c - 0x30);
  }
  if (result > 65535) {
    if (value.length >= 19) int.parse(value);
    return -1;
  }
  return result;
}

/// Draft `k` tags: canonical integers from 0 to 65535,
/// without repeats and never 31234 (the draft is of
/// *another* kind). Returns a rejection reason if any is
/// malformed, or if [required] and there is none. The tag
/// list is walked in place instead of building the `k`
/// sublist first, and repeats are tracked by value (the
/// common single `k` allocates no set): a 31234 with ten
/// `k` tags paid ~5.8 us of validation against ~2.0 us,
/// AOT, alternating rounds (external bench,
/// which also sweeps old against new over 61,482 cases).
String? _kTagsReason(Event event, {required bool required}) {
  var count = 0;
  var first = -1;
  Set<int>? seen;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'k') continue;
    count++;
    final value = t.length == 2 ? _draftKindValue(t[1]) : -1;
    if (value < 0 || value == 31234) {
      return 'invalid: tag k "${t.length > 1 ? t[1] : ''}" no es '
          'un kind válido de borrador (NIP-37)';
    }
    if (seen != null) {
      if (!seen.add(value)) {
        return 'invalid: tag k repetido en borrador (NIP-37)';
      }
    } else if (first < 0) {
      first = value;
    } else if (value == first) {
      return 'invalid: tag k repetido en borrador (NIP-37)';
    } else {
      seen = {first, value};
    }
  }
  if (required && count == 0) {
    return 'invalid: borrador kind 31234 sin tag k con el kind '
        'del evento borrador (NIP-37)';
  }
  return null;
}

/// Whether the 64 characters of [s] starting at [start]
/// are lowercase hex (the `^[0-9a-f]{64}$` RegExp this
/// replaces, without cutting the substring out first).
bool _isHex64At(String s, int start) {
  for (var i = start; i < start + 64; i++) {
    final c = s.codeUnitAt(i);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return false;
    }
  }
  return true;
}

/// Validates the shape of a NIP-37 event. Returns `null` if
/// [event] is not a draft, checkpoint, or private relay
/// list, or if it is well formed; otherwise returns the
/// rejection reason. Only the shape is checked -- the
/// NIP-44 payload is never decrypted, and who may publish
/// or read the event is enforced elsewhere (see the library
/// documentation above).
String? invalidDraftReason(Event event) {
  String invalid(String detail) => 'invalid: $detail (NIP-37)';
  switch (event.kind) {
    case 31234:
      var dCount = 0;
      List<String>? d;
      for (final t in event.tags) {
        if (t.isNotEmpty && t[0] == 'd') {
          dCount++;
          d ??= t;
        }
      }
      if (dCount != 1 || d!.length != 2 || d[1].isEmpty) {
        return invalid(
          'borrador kind 31234 exige exactamente '
          'un tag d no vacío que lo identifique',
        );
      }
      final reasonK = _kTagsReason(event, required: true);
      if (reasonK != null) return reasonK;
      // Empty means the draft was deleted; otherwise the
      // content must be a NIP-44 v2 payload.
      if (event.content.isNotEmpty && !isValidNip44Payload(event.content)) {
        return invalid(
          'borrador kind 31234 sin payload NIP-44 '
          'v2 válido (vacío solo para señalar borrado)',
        );
      }
      return null;
    case 1234:
      var aCount = 0;
      List<String>? a;
      for (final t in event.tags) {
        if (t.isNotEmpty && t[0] == 'a') {
          aCount++;
          a ??= t;
        }
      }
      if (aCount != 1 || a!.length < 2 || a.length > 3) {
        return invalid(
          'checkpoint kind 1234 exige exactamente '
          'un tag a a su borrador 31234',
        );
      }
      // "31234:" + 64 hex + ":" + a non-empty d, scanned in
      // place: the old version cut substrings out and ran a
      // hex64 RegExp over one of them (and threw RangeError
      // on a coordinate shorter than 6 characters, where
      // this returns the rejection reason; the event was
      // rejected either way). A checkpoint with hint and
      // `k` paid ~5.3 us of validation against ~0.64 us.
      final coordinate = a[1];
      if (coordinate.length < 72 ||
          !coordinate.startsWith('31234:') ||
          coordinate.codeUnitAt(70) != 0x3a || // :
          !_isHex64At(coordinate, 6)) {
        return invalid(
          'tag a de checkpoint debe ser '
          '"31234:<pubkey>:<d>" del borrador padre',
        );
      }
      if (event.pubkey.length != 64 ||
          !coordinate.startsWith(event.pubkey, 6)) {
        return invalid(
          'checkpoint kind 1234 de borrador ajeno: '
          'la coordenada a debe ser del propio autor',
        );
      }
      if (a.length == 3 && a[2].isNotEmpty && !isValidRelayUrl(a[2])) {
        return invalid(
          'hint de relay del tag a de checkpoint '
          'no es URL ws(s)',
        );
      }
      final reasonK = _kTagsReason(event, required: false);
      if (reasonK != null) return reasonK;
      if (!isValidNip44Payload(event.content)) {
        return invalid(
          'checkpoint kind 1234 sin payload '
          'NIP-44 v2 válido',
        );
      }
      return null;
    case 10013:
      for (final t in event.tags) {
        if (t.isEmpty) continue;
        final name = t[0];
        if (name != '-' && name != 'nonce' && name != 'expiration') {
          return invalid(
            'kind 10013 sin tags públicos: la lista '
            'de relays privados va cifrada en content, un tag '
            '"$name" la filtraría',
          );
        }
      }
      if (!isValidNip44Payload(event.content)) {
        return invalid(
          'kind 10013 sin payload NIP-44 v2 válido '
          'con los tags relay privados',
        );
      }
      return null;
    default:
      return null;
  }
}
