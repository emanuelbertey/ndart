// NIP-88, kind 1068: a poll.
//
// Kind 1068 asks a question: `content` holds the question
// and each `option` tag is `["option", <id>, <label>]` with
// an alphanumeric id that responses (kind 1018) point back
// to. `polltype` is `singlechoice` (the default when the
// tag is absent) or `multiplechoice`, `relay` tags say
// where responses are expected, and `endsAt` is the unix
// timestamp when voting closes. The relay only validates
// the shape and stores/broadcasts; counting votes is the
// client's job.
//
// This example builds a poll, checks it with the same
// validation the relay runs, answers it with a kind 1018
// response, and shows a broken poll.
//
// Run it from the package root:
//
//   dart run example/nip88/kind1068.dart

import 'package:ndart/keys.dart';
import 'package:ndart/poll.dart';
import 'package:ndart/event.dart';

void main() {
  final ana = NostrKeys.generate();
  final beto = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The poll: the question in `content`, two options with
  // short ids, the relay expecting responses, an explicit
  // single-choice type and a closing time one day ahead.
  final poll = Event.create(
    ana,
    kind: 1068,
    content: 'Tabs or spaces?',
    createdAt: now,
    tags: [
      ['option', 'tabs', 'Tabs'],
      ['option', 'spaces', 'Spaces'],
      ['relay', 'wss://relay.example.com'],
      ['polltype', 'singlechoice'],
      ['endsAt', '${now + 86400}'],
    ],
  );
  print('poll valid: ${invalidPollReason(poll) == null}');

  // A response points at the poll with a single `e` tag
  // and names the chosen option ids in `response` tags.
  final response = Event.create(
    beto,
    kind: 1018,
    content: '',
    createdAt: now + 10,
    tags: [
      ['e', poll.id, 'wss://relay.example.com'],
      ['response', 'spaces'],
    ],
  );
  print('response valid: ${invalidPollReason(response) == null}');

  // A poll needs at least two options, so the relay
  // rejects this one instead of storing it.
  final broken = Event.create(
    ana,
    kind: 1068,
    content: 'Only one way?',
    createdAt: now + 20,
    tags: [
      ['option', 'yes', 'Yes'],
    ],
  );
  print('one option only: ${invalidPollReason(broken)}');
}
