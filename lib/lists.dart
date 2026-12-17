/// NIP-51 lists, relay side: standard replaceable lists
/// (mute 10000, pinned 10001, bookmarks 10003, and so on)
/// and addressable sets with a `d` tag (follow sets 30000,
/// relay sets 30002, bookmark/curation/mute/emoji sets,
/// starter packs 39089, and more). Public items live in
/// tags; private items are NIP-44/NIP-04 encrypted in
/// `content`, which the relay cannot and must not read.
/// Replacement per author and kind (plus `d` for sets) is
/// already handled by NIP-01/SQLite; here only the shape
/// is validated: the item tags expected for each kind with
/// sound values, exactly one `d` on sets (on 30007 the `d`
/// is the muted kind), and no private items in plain text
/// in `content`. Kind 10002 is not NIP-51: it is NIP-65
/// and is validated by relay_list.dart (ws(s) `r` tags,
/// no repeats, read/write markers).
library;

import 'event.dart';
import 'limits.dart';

/// Known NIP-51 kinds mapped to the item tag names they
/// are expected to carry.
const _itemsByKind = <int, Set<String>>{
  // Standard lists (replaceable, one per author).
  10000: {'p', 't', 'word', 'e'}, // mute
  10001: {'e'}, // pinned notes
  10003: {'e', 'a'}, // bookmarks
  10004: {'a'}, // communities (NIP-72)
  10005: {'e'}, // public chats (NIP-28)
  10006: {'relay'}, // blocked relays
  10007: {'relay'}, // search relays
  10008: {'a', 'e'}, // profile badges (NIP-58)
  10009: {'group', 'r'}, // simple groups (NIP-29)
  10012: {'relay', 'a'}, // relay feeds
  // 10013 is not here: NIP-37 private relays, the list goes
  // encrypted in content with no public tags (lib/draft.dart).
  10015: {'t', 'a'}, // interests
  10017: {'p'}, // git authors (NIP-34)
  10018: {'a'}, // git repositories (NIP-34)
  10020: {'p'}, // media follows
  10021: {'a'}, // favorite follow sets
  10026: {'a'}, // subscribed mute sets
  10030: {'emoji', 'a'}, // emojis (NIP-30)
  10050: {'relay'}, // DM relays (NIP-17)
  10054: {'p', 'url'}, // favorite podcasts
  10063: {'server'}, // blossom servers
  10064: {'p'}, // authored podcasts
  10101: {'p'}, // good wiki authors (NIP-54)
  10102: {'relay'}, // good wiki relays (NIP-54)
  10992: {'a'}, // slash commands
  // Sets (addressable, several per author by `d`).
  30000: {'p'}, // follow sets
  30002: {'relay'}, // relay sets
  30003: {'e', 'a'}, // bookmark sets
  30004: {'a', 'e'}, // curation sets (articles/notes)
  30005: {'e'}, // curation sets (videos)
  30006: {'e'}, // curation sets (pictures)
  30007: {'p'}, // kind mute sets, d = kind
  30008: {'a', 'e'}, // badge sets (NIP-58)
  30015: {'t'}, // interest sets
  30029: {'p', 't', 'word', 'e'}, // mute sets
  30030: {'emoji'}, // emoji sets (NIP-30)
  30267: {'a'}, // app curation sets
  // 31924 is not here: it is the NIP-52 calendar
  // (lib/calendar.dart), with a required title and `a` only
  // to 31922/31923.
  39089: {'p'}, // starter packs
  39092: {'p'}, // media starter packs
};

/// The universe of item tags: one of these out of place on
/// a kind is an invalid shape; any other tag (expiration,
/// alt, client, title, and so on) passes, for forward
/// compatibility.
const _itemTags = {
  'p',
  'e',
  'a',
  't',
  'word',
  'relay',
  'server',
  'emoji',
  'group',
  'r',
  'url',
};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _shortcode = RegExp(r'^[A-Za-z0-9_+-]+$');

bool _isCoordinate(String value) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return false;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0) return false;
  final kind = int.tryParse(value.substring(0, i1));
  if (kind == null || kind < 0 || kind > 65535) return false;
  // The `d` may contain ':' and may be empty on replaceables.
  return _hex64.hasMatch(value.substring(i1 + 1, i2));
}

String? _itemReason(List<String> tag) {
  final name = tag[0];
  if (tag.length < 2 || tag[1].isEmpty) {
    return 'invalid: ítem $name sin valor en lista NIP-51';
  }
  final value = tag[1];
  switch (name) {
    case 'p':
    case 'e':
      if (!_hex64.hasMatch(value)) {
        return 'invalid: ítem $name no es hex de 64 en lista NIP-51';
      }
    case 'a':
      if (!_isCoordinate(value)) {
        return 'invalid: ítem a no es coordenada kind:pubkey:d '
            'en lista NIP-51';
      }
    case 't':
      if (value.trim().isEmpty || value.contains(RegExp(r'\s'))) {
        return 'invalid: ítem t no es hashtag en lista NIP-51';
      }
    case 'word':
      // The spec asks for the word in lowercase.
      if (value != value.toLowerCase() || value.trim().isEmpty) {
        return 'invalid: ítem word debe ir en minúsculas en lista '
            'NIP-51';
      }
    case 'relay':
      if (!value.startsWith('ws://') && !value.startsWith('wss://')) {
        return 'invalid: ítem relay no es URL ws(s) en lista NIP-51';
      }
    case 'server':
    case 'r':
    case 'url':
      if (!value.startsWith('https://') && !value.startsWith('http://')) {
        return 'invalid: ítem $name no es URL http(s) en lista '
            'NIP-51';
      }
    case 'emoji':
      // ["emoji", shortcode, url] (NIP-30).
      if (!_shortcode.hasMatch(value) ||
          tag.length < 3 ||
          !(tag[2].startsWith('https://') || tag[2].startsWith('http://'))) {
        return 'invalid: ítem emoji sin shortcode/URL en lista NIP-51';
      }
    case 'group':
      // ["group", id, relay-url, name?] (NIP-29).
      if (tag.length < 3 ||
          !(tag[2].startsWith('ws://') || tag[2].startsWith('wss://'))) {
        return 'invalid: ítem group sin relay ws(s) en lista NIP-51';
      }
  }
  return null;
}

/// Null if the event is not a NIP-51 list/set or is well
/// formed; otherwise the rejection reason.
String? invalidListReason(Event event) {
  final expected = _itemsByKind[event.kind];
  if (expected == null) return null;

  // Private items: encrypted in content. A plain-text JSON
  // array/object is the unencrypted private list: not stored.
  final content = event.content.trim();
  if (content.startsWith('[') || content.startsWith('{')) {
    try {
      boundedJsonDecode(content);
      return 'invalid: ítems privados NIP-51 en texto plano, '
          'deben ir cifrados (NIP-44)';
    } catch (_) {
      // Not JSON: ciphertext or something else, not the
      // relay's business.
    }
  }

  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  if (event.isAddressable) {
    // Set: the `d` is its editable identity, exactly one.
    final ds = tags('d');
    if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
      return 'invalid: set NIP-51 kind ${event.kind} exige '
          'exactamente un tag d no vacío';
    }
    if (event.kind == 30007) {
      final mutedKind = int.tryParse(ds.single[1]);
      if (mutedKind == null || mutedKind < 0 || mutedKind > 65535) {
        return 'invalid: en kind mute set 30007 NIP-51 el tag d '
            'debe ser el kind silenciado';
      }
    }
    // Optional set metadata, no duplicates, none empty.
    for (final name in ['title', 'image', 'description']) {
      final found = tags(name);
      if (found.length > 1) {
        return 'invalid: tag $name duplicado en set NIP-51';
      }
      if (found.isEmpty) continue;
      final tag = found.single;
      if (tag.length < 2 || tag[1].trim().isEmpty) {
        return 'invalid: tag $name vacío en set NIP-51';
      }
      if (name == 'image' &&
          !(tag[1].startsWith('https://') || tag[1].startsWith('http://'))) {
        return 'invalid: tag image de set NIP-51 no es URL http(s)';
      }
    }
  }

  for (final tag in event.tags) {
    if (tag.isEmpty || !_itemTags.contains(tag[0])) continue;
    if (!expected.contains(tag[0])) {
      return 'invalid: ítem ${tag[0]} no va en lista NIP-51 '
          'kind ${event.kind}';
    }
    final reason = _itemReason(tag);
    if (reason != null) return reason;
  }
  return null;
}
