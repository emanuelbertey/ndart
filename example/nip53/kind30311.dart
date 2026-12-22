// NIP-53, kind 30311: a live event.
//
// Kind 30311 announces a live activity (a stream, a talk,
// a concert). It is addressable: its identity is
// author + kind + `d` tag, so publishing again with the
// same `d` edits the announcement in place — that is how
// `status` moves planned -> live -> ended and how the
// participant counts are refreshed. Participants ride in
// `p` tags as `["p", <pubkey>, <relay hint>, <role>]`,
// with an optional hex128 agreement proof as fifth
// element; live chat (kind 1311) and presence (kind
// 10312) attach to it by an `a` tag holding the
// coordinate `30311:<pubkey>:<d>`.
//
// This example builds a live announcement, checks it with
// the same validation the relay runs, and shows a chat
// message bound to it plus a broken announcement.
//
// Run it from the package root:
//
//   dart run example/nip53/kind30311.dart

import 'package:ndart/keys.dart';
import 'package:ndart/live.dart';
import 'package:ndart/event.dart';

void main() {
  final host = NostrKeys.generate();
  final speaker = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The announcement: one `d`, title/summary/image, the
  // stream URL, start time, live status, counts, the
  // relays carrying the chat and the participants with
  // their roles.
  final live = Event.create(
    host,
    kind: 30311,
    content: '',
    createdAt: now,
    tags: [
      ['d', 'charla-1'],
      ['title', 'Relay talk'],
      ['summary', 'How ndart is doing'],
      ['image', 'https://example.com/cover.jpg'],
      ['t', 'nostr'],
      ['streaming', 'https://example.com/live.m3u8'],
      ['starts', '$now'],
      ['status', 'live'],
      ['current_participants', '3'],
      ['total_participants', '10'],
      ['relays', 'wss://relay.example.com'],
      ['p', host.publicKey, '', 'Host'],
      ['p', speaker.publicKey, 'wss://relay.example.com', 'Speaker'],
    ],
  );
  print('live event valid: ${invalidLiveReason(live) == null}');

  // A live chat message points back at the activity with
  // a single `a` tag holding its coordinate.
  final chat = Event.create(
    speaker,
    kind: 1311,
    content: 'hello everyone',
    createdAt: now + 10,
    tags: [
      ['a', '30311:${host.publicKey}:charla-1', 'wss://relay.example.com'],
    ],
  );
  print('live chat valid: ${invalidLiveReason(chat) == null}');

  // An end before the start makes no sense, so the relay
  // rejects the announcement instead of storing it.
  final broken = Event.create(
    host,
    kind: 30311,
    content: '',
    createdAt: now + 20,
    tags: [
      ['d', 'charla-1'],
      ['starts', '${now + 100}'],
      ['ends', '$now'],
      ['status', 'planned'],
    ],
  );
  print('ends before starts: ${invalidLiveReason(broken)}');
}
