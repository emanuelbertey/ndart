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
import 'hex.dart';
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

/// Whether [c] is whitespace `String.trim` removes (Unicode
/// White_Space plus the BOM, same set comment.dart scans).
bool _isTrimSpace(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0d) ||
    c == 0x85 ||
    c == 0xa0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202f ||
    c == 0x205f ||
    c == 0x3000 ||
    c == 0xfeff;

/// Whether [value] is empty after `trim`, scanned without
/// copying it.
bool _isBlank(String value) {
  for (var i = 0; i < value.length; i++) {
    if (!_isTrimSpace(value.codeUnitAt(i))) return false;
  }
  return true;
}

/// Whether [value] is a `kind:pubkey:d` coordinate (the `d`
/// may contain ':' and may be empty on replaceables),
/// scanned in place. The hex64 RegExp this replaces cost
/// ~1.4 us per item, so a 100-item mute or follow list paid
/// ~160 us in this module against ~18 us scanned, AOT,
/// alternating rounds (external bench, which also
/// sweeps old against new over 151k cases). A kind part that
/// is not plain digits (`+30023`, `0x7537`, spaces) keeps
/// the old `int.tryParse` verdict.
bool _isCoordinate(String value) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return false;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0) return false;
  var kind = 0;
  var over = false;
  for (var i = 0; i < i1; i++) {
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) {
      final parsed = int.tryParse(value.substring(0, i1));
      if (parsed == null || parsed < 0 || parsed > 65535) return false;
      return isLowercaseHex(value.substring(i1 + 1, i2), 64);
    }
    if (!over) {
      kind = kind * 10 + (c - 0x30);
      if (kind > 65535) over = true;
    }
  }
  if (over || i2 - i1 != 65) return false;
  for (var i = i1 + 1; i < i2; i++) {
    final c = value.codeUnitAt(i);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return false;
    }
  }
  return true;
}

/// Whether [value] is a hashtag item: the old check was
/// `trim().isNotEmpty && !contains(RegExp(r'\s'))`, building
/// a fresh RegExp per `t` tag. The trim set minus the `\s`
/// set is only U+0085, so a value with no `\s` is blank
/// exactly when every character is U+0085.
bool _isHashtag(String value) {
  var allNel = true;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c != 0x85) allNel = false;
    if (c <= 0x20) {
      if (c == 0x20 || (c >= 0x09 && c <= 0x0d)) return false;
    } else if (c == 0xa0 ||
        c == 0x1680 ||
        (c >= 0x2000 && c <= 0x200a) ||
        c == 0x2028 ||
        c == 0x2029 ||
        c == 0x202f ||
        c == 0x205f ||
        c == 0x3000 ||
        c == 0xfeff) {
      return false;
    }
  }
  return !allNel;
}

/// Whether [value] is a lowercase, non-blank `word` item:
/// the old check copied it with `toLowerCase()` and
/// `trim()`. ASCII is scanned; anything beyond falls back
/// to the old comparison, so Unicode casing verdicts
/// (ß, İ, ﬀ) are unchanged.
bool _isLowercaseWord(String value) {
  var anyNonBlank = false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c > 0x7f) {
      return value == value.toLowerCase() && !_isBlank(value);
    }
    if (c >= 0x41 && c <= 0x5a) return false;
    if (!_isTrimSpace(c)) anyNonBlank = true;
  }
  return anyNonBlank;
}

/// Whether [value] is an emoji shortcode
/// (`^[A-Za-z0-9_+-]+$`, the RegExp this replaces).
bool _isShortcode(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final ok =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x5f || // _
        c == 0x2b || // +
        c == 0x2d; // -
    if (!ok) return false;
  }
  return true;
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
      if (!isLowercaseHex(value, 64)) {
        return 'invalid: ítem $name no es hex de 64 en lista NIP-51';
      }
    case 'a':
      if (!_isCoordinate(value)) {
        return 'invalid: ítem a no es coordenada kind:pubkey:d '
            'en lista NIP-51';
      }
    case 't':
      if (!_isHashtag(value)) {
        return 'invalid: ítem t no es hashtag en lista NIP-51';
      }
    case 'word':
      // The spec asks for the word in lowercase.
      if (!_isLowercaseWord(value)) {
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
      if (!_isShortcode(value) ||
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
  // The first non-blank character decides, scanned instead of
  // copying the content with trim(); only edge whitespace
  // pays the trim copy the JSON decoder would not accept
  // itself (NBSP, BOM).
  final raw = event.content;
  var first = 0;
  while (first < raw.length && _isTrimSpace(raw.codeUnitAt(first))) {
    first++;
  }
  if (first < raw.length && (raw[first] == '[' || raw[first] == '{')) {
    final content = first > 0 || _isTrimSpace(raw.codeUnitAt(raw.length - 1))
        ? raw.trim()
        : raw;
    try {
      boundedJsonDecode(content);
      return 'invalid: ítems privados NIP-51 en texto plano, '
          'deben ir cifrados (NIP-44)';
    } catch (_) {
      // Not JSON: ciphertext or something else, not the
      // relay's business.
    }
  }

  if (!event.isAddressable) {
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

  // Set: one pass collects the `d` and the optional metadata
  // (counts and first tag each) plus the first item error,
  // judged afterwards in the old precedence: `d`, muted kind,
  // title, image, description, items. This replaces four
  // full tag scans building a list per name.
  var dCount = 0;
  List<String>? dTag;
  var titleCount = 0, imageCount = 0, descriptionCount = 0;
  List<String>? titleTag, imageTag, descriptionTag;
  String? itemError;
  for (final tag in event.tags) {
    if (tag.isEmpty) continue;
    final name = tag[0];
    switch (name) {
      case 'd':
        dCount++;
        dTag ??= tag;
      case 'title':
        titleCount++;
        titleTag ??= tag;
      case 'image':
        imageCount++;
        imageTag ??= tag;
      case 'description':
        descriptionCount++;
        descriptionTag ??= tag;
      default:
        if (itemError == null && _itemTags.contains(name)) {
          if (!expected.contains(name)) {
            itemError =
                'invalid: ítem $name no va en lista NIP-51 '
                'kind ${event.kind}';
          } else {
            itemError = _itemReason(tag);
          }
        }
    }
  }
  // The `d` is the set's editable identity, exactly one.
  if (dCount != 1 || dTag!.length < 2 || dTag[1].isEmpty) {
    return 'invalid: set NIP-51 kind ${event.kind} exige '
        'exactamente un tag d no vacío';
  }
  if (event.kind == 30007) {
    final mutedKind = int.tryParse(dTag[1]);
    if (mutedKind == null || mutedKind < 0 || mutedKind > 65535) {
      return 'invalid: en kind mute set 30007 NIP-51 el tag d '
          'debe ser el kind silenciado';
    }
  }
  // Optional set metadata, no duplicates, none empty.
  final meta = [
    ('title', titleCount, titleTag),
    ('image', imageCount, imageTag),
    ('description', descriptionCount, descriptionTag),
  ];
  for (final (name, count, tag) in meta) {
    if (count > 1) {
      return 'invalid: tag $name duplicado en set NIP-51';
    }
    if (count == 0) continue;
    if (tag!.length < 2 || _isBlank(tag[1])) {
      return 'invalid: tag $name vacío en set NIP-51';
    }
    if (name == 'image' &&
        !(tag[1].startsWith('https://') || tag[1].startsWith('http://'))) {
      return 'invalid: tag image de set NIP-51 no es URL http(s)';
    }
  }
  return itemError;
}
