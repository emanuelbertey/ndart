/// State of a NIP-29 group rebuilt from its moderation
/// sequence: members, roles, metadata, flags and pins.
library;

import 'event.dart';

/// Pattern for a 64-character hex pubkey or id.
const groupHex64 = r'^[0-9a-f]{64}$';

/// Roles with moderation privileges in the group.
const groupPrivilegedRoles = {'admin', 'moderator'};

/// Group flags recognized in the metadata (NIP-29).
const groupFlags = {'private', 'restricted', 'hidden', 'closed'};

/// Recognized group metadata fields (NIP-29).
const groupFields = {'name', 'picture', 'banner', 'about'};

/// Rebuilt state of a NIP-29 group: it is filled by applying
/// the group's moderation and metadata events in order.
class GroupState {
  /// Creates the empty state for group [id].
  GroupState(this.id);

  /// Group id (the `h`/`d` tag value).
  final String id;

  /// Whether the group exists (was created and not deleted).
  bool exists = false;

  /// Pubkeys of the current members.
  final members = <String>{};

  /// Roles by pubkey (e.g. `admin`, `moderator`).
  final roles = <String, Set<String>>{};

  /// Current metadata fields (`name`, `about`, ...).
  final fields = <String, String>{};

  /// Current flags (`private`, `hidden`, ...).
  final flags = <String>{};

  /// Kinds allowed per `supported_kinds`, or null when the
  /// metadata does not declare it.
  List<int>? supportedKinds;

  /// The group's pins, each one as the tag's list of strings.
  final pins = <List<String>>[];

  /// Whether the group is private (`private` flag).
  bool get isPrivate => flags.contains('private');

  /// Whether the group is restricted (`restricted` flag).
  bool get isRestricted => flags.contains('restricted');

  /// Whether the group is hidden (`hidden` flag).
  bool get isHidden => flags.contains('hidden');

  /// Whether the group is closed (`closed` flag).
  bool get isClosed => flags.contains('closed');

  /// Whether [pubkey] holds the `admin` role in the group.
  bool isAdmin(String pubkey) => roles[pubkey]?.contains('admin') ?? false;

  /// Whether [pubkey] is a moderator (or admin) of the group.
  bool isModerator(String pubkey) =>
      isAdmin(pubkey) || (roles[pubkey]?.contains('moderator') ?? false);
}

/// Applies the full metadata of a 9002/39000/9007 event to
/// [state]: fields, flags and supported_kinds end up exactly
/// as the event says (whatever is absent is removed).
void applyGroupMetadata(GroupState state, Event e) {
  state.fields.clear();
  state.flags.clear();
  state.supportedKinds = null;
  for (final t in e.tags) {
    if (t.isEmpty) continue;
    if (groupFields.contains(t[0]) && t.length >= 2) {
      state.fields[t[0]] = t[1];
    } else if (groupFlags.contains(t[0])) {
      state.flags.add(t[0]);
    } else if (t[0] == 'supported_kinds') {
      state.supportedKinds = [
        for (final v in t.sublist(1))
          if (int.tryParse(v) != null) int.parse(v),
      ];
    }
  }
}
