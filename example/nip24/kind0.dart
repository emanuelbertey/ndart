// NIP-24, kind 0: extra profile metadata fields.
//
// NIP-01 kind 0 carries the profile as stringified JSON in
// `content`. NIP-24 adds optional fields on top of the base
// ones: `display_name`, `website`, `banner`, `bot` (a
// boolean) and `birthday` (an object with optional `year`,
// `month` and `day`). Non-empty `picture`, `website` and
// `banner` must be http(s) URLs. Unknown fields pass
// through, so future NIPs can extend the profile without
// breaking relays. NIP-24 also covers the generic tags:
// `t` hashtags must be lowercase with no spaces, and `r`
// must be an http(s) web URL, in any kind where another
// NIP does not give those tags a different meaning.
//
// This example builds a valid kind 0 profile, a note with
// valid `t`/`r` tags, and one profile whose `website` is
// not a URL, and shows the relay-side validation helper
// accepting the first two and explaining the rejection.
//
// Run it from the package root:
//
//   dart run example/nip24/kind0.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/profile.dart';

void main() {
  final author = NostrKeys.generate();

  final profile = Event.create(
    author,
    kind: 0,
    content: jsonEncode({
      'name': 'ana',
      'display_name': 'Ana',
      'about': 'Testing ndart examples',
      'picture': 'https://example.com/ana.png',
      'website': 'https://example.com',
      'banner': 'https://example.com/banner.jpg',
      'bot': false,
      'birthday': {'month': 5, 'day': 17},
    }),
  );
  // Null means well formed under NIP-24.
  print('profile event id: ${profile.id}');
  print(
    'valid profile rejected for: '
    '${invalidProfileReason(profile)}',
  );

  final note = Event.create(
    author,
    kind: 1,
    content: 'Reading about #nostr',
    tags: [
      // Hashtags are lowercase, without spaces or the '#'.
      ['t', 'nostr'],
      // A web reference linked from the note.
      ['r', 'https://example.com/article'],
    ],
  );
  print('valid note rejected for: ${invalidProfileReason(note)}');

  final invalid = Event.create(
    author,
    kind: 0,
    content: jsonEncode({
      'name': 'ana',
      // Not an http(s) URL: the relay rejects the profile.
      'website': 'example.com',
    }),
  );
  print(
    'invalid profile rejected for: '
    '${invalidProfileReason(invalid)}',
  );
}
