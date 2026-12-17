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

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _canonicalKind = RegExp(r'^(0|[1-9]\d*)$');

/// Draft `k` tags: canonical integers from 0 to 65535,
/// without repeats and never 31234 (the draft is of
/// *another* kind). Returns a rejection reason if any is
/// malformed, or if [required] and there is none.
String? _kTagsReason(Event event, {required bool required}) {
  final ks = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'k') t,
  ];
  if (required && ks.isEmpty) {
    return 'invalid: borrador kind 31234 sin tag k con el kind '
        'del evento borrador (NIP-37)';
  }
  final seen = <String>{};
  for (final k in ks) {
    if (k.length != 2 ||
        !_canonicalKind.hasMatch(k[1]) ||
        int.parse(k[1]) > 65535 ||
        k[1] == '31234') {
      return 'invalid: tag k "${k.length > 1 ? k[1] : ''}" no es '
          'un kind válido de borrador (NIP-37)';
    }
    if (!seen.add(k[1])) {
      return 'invalid: tag k repetido en borrador (NIP-37)';
    }
  }
  return null;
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
      final ds = [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == 'd') t,
      ];
      if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
        return invalid('borrador kind 31234 exige exactamente '
            'un tag d no vacío que lo identifique');
      }
      final reasonK = _kTagsReason(event, required: true);
      if (reasonK != null) return reasonK;
      // Empty means the draft was deleted; otherwise the
      // content must be a NIP-44 v2 payload.
      if (event.content.isNotEmpty && !isValidNip44Payload(event.content)) {
        return invalid('borrador kind 31234 sin payload NIP-44 '
            'v2 válido (vacío solo para señalar borrado)');
      }
      return null;
    case 1234:
      final as = [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == 'a') t,
      ];
      if (as.length != 1 || as.single.length < 2 || as.single.length > 3) {
        return invalid('checkpoint kind 1234 exige exactamente '
            'un tag a a su borrador 31234');
      }
      final coordinate = as.single[1];
      final cut = coordinate.indexOf(':', 6);
      if (!coordinate.startsWith('31234:') ||
          cut < 0 ||
          !_hex64.hasMatch(coordinate.substring(6, cut)) ||
          coordinate.substring(cut + 1).isEmpty) {
        return invalid('tag a de checkpoint debe ser '
            '"31234:<pubkey>:<d>" del borrador padre');
      }
      if (coordinate.substring(6, cut) != event.pubkey) {
        return invalid('checkpoint kind 1234 de borrador ajeno: '
            'la coordenada a debe ser del propio autor');
      }
      if (as.single.length == 3) {
        final hint = as.single[2];
        final uri = Uri.tryParse(hint);
        if (hint.isNotEmpty &&
            (uri == null ||
                (uri.scheme != 'ws' && uri.scheme != 'wss') ||
                uri.host.isEmpty)) {
          return invalid('hint de relay del tag a de checkpoint '
              'no es URL ws(s)');
        }
      }
      final reasonK = _kTagsReason(event, required: false);
      if (reasonK != null) return reasonK;
      if (!isValidNip44Payload(event.content)) {
        return invalid('checkpoint kind 1234 sin payload '
            'NIP-44 v2 válido');
      }
      return null;
    case 10013:
      for (final t in event.tags) {
        if (t.isEmpty) continue;
        if (!const {'-', 'nonce', 'expiration'}.contains(t[0])) {
          return invalid('kind 10013 sin tags públicos: la lista '
              'de relays privados va cifrada en content, un tag '
              '"${t[0]}" la filtraría');
        }
      }
      if (!isValidNip44Payload(event.content)) {
        return invalid('kind 10013 sin payload NIP-44 v2 válido '
            'con los tags relay privados');
      }
      return null;
    default:
      return null;
  }
}
