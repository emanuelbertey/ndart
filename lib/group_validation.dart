/// Validation of NIP-29 group events: relay-only metadata
/// 39000-39005, `previous` references, late publication,
/// supported_kinds and restricted groups. Every check returns
/// a rejection reason string, or null when the event passes.
library;

import 'group_state.dart';
import 'event.dart';
import 'group_rebuild.dart';
import 'session.dart';
import 'group_tags.dart';

/// Checks the tags of a kind 39000 group metadata event:
/// subgroups and LiveKit (`parent`, `child`, `livekit`) are
/// unsupported, known group fields must not be empty,
/// `picture` and `banner` must be http(s) URLs, and every
/// `supported_kinds` value must be a kind number. Returns the
/// rejection reason, or null when the metadata is valid.
String? invalidGroupMetadataReason(Event e) {
  for (final t in e.tags) {
    if (t.isEmpty) continue;
    if (t[0] == 'parent' || t[0] == 'child' || t[0] == 'livekit') {
      return 'unsupported: subgrupos/LiveKit NIP-29 no implementados '
          'en este relay';
    }
    if (groupFields.contains(t[0]) && (t.length < 2 || t[1].trim().isEmpty)) {
      return 'invalid: campo ${t[0]} vacío en metadata de grupo (NIP-29)';
    }
    if ((t[0] == 'picture' || t[0] == 'banner') &&
        t.length >= 2 &&
        !(t[1].startsWith('https://') || t[1].startsWith('http://'))) {
      return 'invalid: ${t[0]} de grupo no es URL http(s) (NIP-29)';
    }
    if (t[0] == 'supported_kinds') {
      for (final v in t.sublist(1)) {
        final k = int.tryParse(v);
        if (k == null || k < 0 || k > 65535) {
          return 'invalid: supported_kinds con kind no numérico (NIP-29)';
        }
      }
    }
  }
  return null;
}

/// Checks the `previous` tags of a group event: each
/// reference must be an 8-character lowercase hex prefix of
/// an event id that already exists in this relay's store.
/// Returns the rejection reason, or null when every reference
/// resolves (or there are none).
String? invalidGroupPreviousReason(Session session, Event e) {
  for (final t in groupTags(e, 'previous')) {
    for (final ref in t.sublist(1)) {
      if (!RegExp(r'^[0-9a-f]{8}$').hasMatch(ref)) {
        return 'invalid: referencia previous no es prefijo hex de '
            '8 caracteres (NIP-29)';
      }
      final rows = session.store.prepared.selectPrepared(
        'SELECT 1 FROM events WHERE id >= ? AND id < ? LIMIT 1',
        [ref, '${ref}g'],
      );
      if (rows.isEmpty) {
        return 'invalid: referencia previous $ref no existe en '
            'este relay (NIP-29)';
      }
    }
  }
  return null;
}

/// Checks the timestamp of a group event: `created_at` more
/// than 2 hours in the past is a late publication, and more
/// than 15 minutes in the future is rejected too. Returns the
/// rejection reason, or null when the timestamp is in range.
String? invalidLateGroupReason(Event e) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  if (e.createdAt < now - 2 * 3600) {
    return 'invalid: publicación tardía en grupo, created_at de '
        'hace más de 2 h (NIP-29)';
  }
  if (e.createdAt > now + 900) {
    return 'invalid: created_at futuro en grupo (NIP-29)';
  }
  return null;
}

/// Validates a normal event carrying an `h` group tag and the
/// relay-signed metadata kinds 39000-39005. Metadata must
/// have exactly one non-empty `d` tag and be signed by the
/// relay itself; a managed-group event must have a single
/// valid `h` tag, pass the `previous` and timestamp checks,
/// use a kind the group supports, and come from a member
/// when the group is restricted. Events for unmanaged groups
/// (open C7 channels) and events with no group tag pass
/// untouched. Returns null when the event may follow the
/// normal path, or the rejection reason.
String? invalidGroupEventReason(Session session, Event e) {
  // No h tag and no group metadata: nothing to validate, and
  // no tag scan for every EVENT (see Event.tagNames).
  if ((e.kind < 39000 || e.kind > 39005) && !e.hasTag('h')) {
    return null;
  }
  if (e.kind >= 39000 && e.kind <= 39005) {
    final ds = groupTags(e, 'd');
    if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
      return 'invalid: metadata de grupo exige un tag d (NIP-29)';
    }
    if (session.identity == null || e.pubkey != session.identity!.publicKey) {
      return 'invalid: kind ${e.kind} solo lo firma el relay '
          '(NIP-29)';
    }
    if (e.kind == 39000) return invalidGroupMetadataReason(e);
    if (e.kind == 39001 || e.kind == 39002) {
      for (final t in groupTags(e, 'p')) {
        if (t.length < 2 || !RegExp(groupHex64).hasMatch(t[1])) {
          return 'invalid: tag p de metadata de grupo no es '
              'pubkey hex64 (NIP-29)';
        }
      }
    }
    return null;
  }
  final hs = groupTags(e, 'h');
  if (hs.isEmpty) return null;
  if (hs.any((t) => t.length < 2 || t[1].isEmpty || t[1].length > 256)) {
    return 'invalid: tag h de grupo vacío o demasiado largo (NIP-29)';
  }
  final managed = [
    for (final t in hs)
      if (groupState(session, t[1]) != null) t[1],
  ];
  if (managed.isEmpty) return null; // open C7 channel
  if (hs.length != 1) {
    return 'invalid: evento de grupo con más de un tag h (NIP-29)';
  }
  final state = groupState(session, managed.single)!;
  final reason =
      invalidGroupPreviousReason(session, e) ?? invalidLateGroupReason(e);
  if (reason != null) return reason;
  if (state.supportedKinds != null && !state.supportedKinds!.contains(e.kind)) {
    return 'invalid: kind ${e.kind} no soportado en este grupo '
        '(NIP-29 supported_kinds)';
  }
  if (state.isRestricted && !state.members.contains(e.pubkey)) {
    return 'restricted: solo miembros pueden escribir en este '
        'grupo (NIP-29)';
  }
  return null;
}
