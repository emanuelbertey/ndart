// NIP-28, kind 40: creating a public chat channel.
//
// The content is a JSON object with `name` (required,
// non-empty), `about` and `picture` (optional). The id of
// this event becomes the channel id: kind 41 updates the
// metadata with an `e` tag pointing here, kind 42 messages
// point here with an `e` tag marked `root`, kind 43 hides
// a message and kind 44 mutes a user.
//
// This example builds a valid kind 40 event and one with
// an empty name, and shows the relay-side validation
// helper accepting the first and explaining why the
// second is rejected.
//
// Run it from the package root:
//
//   dart run example/nip28/kind40.dart

import 'dart:convert';

import 'package:ndart/channel.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final claves = NostrKeys.generate();

  final valid = Event.create(
    claves,
    kind: 40,
    content: jsonEncode({
      'name': 'general',
      'about': 'Talk about anything',
      'picture': 'https://ejemplo.com/canal.png',
    }),
  );
  // Null means well formed (or not a channel kind). The
  // event id is the channel id other kinds reference.
  print('channel id: ${valid.id}');
  print(
    'valid event rejected for: '
    '${invalidChannelReason(valid)}',
  );

  final invalid = Event.create(
    claves,
    kind: 40,
    // A channel needs a non-empty name.
    content: jsonEncode({'name': ''}),
  );
  print(
    'invalid event rejected for: '
    '${invalidChannelReason(invalid)}',
  );
}
