// NIP-F4, kind 54: a podcast episode.
//
// Each podcast is its own key pair: it publishes replaceable
// kind 10154 metadata about itself and one kind 54 event per
// episode. The episode content is markdown (it may be empty),
// `title` is required, `image` and `description` are optional,
// and there must be at least one `audio` tag holding an
// http(s) URL, with an optional audio media type as the third
// element. Repeat `audio` for variants of the same episode,
// for example an MP3 and an Opus file.
//
// This example builds a valid kind 54 episode and one without
// any `audio` tag, and shows the relay-side validation helper
// accepting the first and explaining why the second is
// rejected.
//
// Run it from the package root:
//
//   dart run example/nipf4/kind54.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/podcast.dart';

void main() {
  // The podcast itself signs its episodes.
  final podcast = NostrKeys.generate();

  final valid = Event.create(
    podcast,
    kind: 54,
    content: 'Show notes in markdown.',
    tags: [
      ['title', 'Episode 1: relays and mate'],
      ['description', 'A first chat about relays.'],
      // Two variants of the same audio.
      ['audio', 'https://example.com/ep1.mp3', 'audio/mpeg'],
      ['audio', 'https://example.com/ep1.ogg', 'audio/ogg; codecs=opus'],
    ],
  );
  // Null means well formed (or not an F4 kind).
  print('episode event id: ${valid.id}');
  print(
    'valid event rejected for: '
    '${invalidPodcastReason(valid)}',
  );

  final invalid = Event.create(
    podcast,
    kind: 54,
    content: 'Show notes in markdown.',
    tags: [
      ['title', 'Episode 1: relays and mate'],
      // No `audio` tag: there is nothing to listen to.
    ],
  );
  print(
    'invalid event rejected for: '
    '${invalidPodcastReason(invalid)}',
  );
}
