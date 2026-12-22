// NIP-78, kind 30078: arbitrary app data.
//
// An app stores its own private data on the relay as a
// kind 30078 event: the `d` tag names the app and the
// context, and the content is free-form (often JSON).
// Because the kind is addressable, publishing again with
// the same `d` replaces the previous value. The relay
// only accepts and serves these events to their owner
// after NIP-42 AUTH.
//
// This example builds a settings event, one without the
// `d` tag (which the relay rejects), and checks both
// with the same validation the relay runs. It also shows
// how the relay tells whether a filter explicitly asks
// for app data.
//
// Run it from the package root:
//
//   dart run example/nip78/kind30078.dart

import 'package:ndart/keys.dart';
import 'package:ndart/app_data.dart';
import 'package:ndart/event.dart';

void main() {
  final me = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  print('app-data kinds: $kindsAppData');
  print('kind 30078 is app data: ${isDataApp(30078)}');
  print('filter asks for app data: ${requestsDataApp([1, 30078])}');
  print('broad filter does not: ${requestsDataApp(null)}');

  // App settings under the app/context name in the `d` tag.
  final settings = Event.create(
    me,
    kind: 30078,
    content: '{"theme":"dark","lang":"es"}',
    createdAt: now,
    tags: [
      ['d', 'my-app/settings'],
    ],
  );
  print('settings valid: ${invalidAppDataReason(settings) == null}');

  // Without a `d` tag the relay cannot tell which app the
  // data belongs to, so it rejects the event.
  final unnamed = Event.create(
    me,
    kind: 30078,
    content: '{"theme":"dark"}',
    createdAt: now + 1,
    tags: [],
  );
  print('missing d rejected: ${invalidAppDataReason(unnamed)}');
}
