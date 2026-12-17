/// NIP-29 relay-based groups, the managed core.
///
/// A group is born with kind 9007 (`create-group`): whoever
/// creates it is member and admin. The state (members, roles,
/// metadata) is rebuilt from the stored canonical moderation
/// sequence (9000/9001/9002/9005/9007/9010, in insertion
/// order) and the relay signs and republishes
/// 39000/39001/39002/39003 (and 39005 pins). Privileged roles:
/// `admin` (everything) and `moderator` (delete-event only);
/// other names are stored without privilege.
///
/// Honest scope: no subgroups and no LiveKit (both optional
/// in the spec; a 9002 carrying `parent`/`livekit` is
/// rejected as `unsupported:`). An `h` tag with no created
/// group stays an open NIP-C7-style channel: the NIP-29 rules
/// apply to managed groups. The invite code (9009) is neither
/// stored nor broadcast in the clear — only its hash, in its
/// own table — so reading the group does not give the invite
/// away; 9021/9022 are not stored either, the canonical
/// sequence is the 9000/9001 the relay emits. `previous` is
/// validated when present (it must exist here), never
/// required.
library;

/// The implementation lives in one file per responsibility
/// (group_state, group_cache, group_rebuild, hidden_groups,
/// group_gate, group_publication, group_validation,
/// group_moderation, group_membership, group_invites,
/// group_tags); this file only re-exports them for whoever
/// imports the whole group feature at once.

export 'group_cache.dart';
export 'group_state.dart';
export 'hidden_groups.dart';
export 'group_invites.dart';
export 'group_membership.dart';
export 'group_moderation.dart';
export 'group_gate.dart';
export 'group_publication.dart';
export 'group_rebuild.dart';
export 'group_tags.dart';
export 'group_validation.dart';
