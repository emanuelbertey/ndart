// NIP-C7, kind 9: a chat message and a quoted reply.
//
// A kind 9 event is a chat message. An `h` tag names the
// channel or group it belongs to (the NIP-29 convention), so
// clients and relays can filter by `#h`. A reply quotes its
// parent with a `q` tag shaped
// ["q", <event-id>, <relay-url>, <pubkey>], which relays can
// filter by `#q` to fetch the replies to one message.
//
// This example builds a message and a reply, then checks both
// with the same shape validation the relay runs, plus two
// malformed messages it rejects.
//
// Run it from the package root:
//
//   dart run example/nipc7/kind9.dart

import 'package:ndart/chat_c7.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final ana = NostrKeys.generate();
  final beto = NostrKeys.generate();

  // A chat message in the "general" channel.
  final hello = Event.create(
    ana,
    kind: kindChatC7,
    content: 'hello chat',
    tags: [
      ['h', 'general'],
    ],
  );
  print('message kind ${hello.kind}: ${hello.content}');
  print('valid: ${invalidChatC7Reason(hello) == null}');

  // A reply quoting the parent message with a `q` tag.
  final reply = Event.create(
    beto,
    kind: kindChatC7,
    content: 'hi ana',
    tags: [
      ['h', 'general'],
      ['q', hello.id, 'wss://relay.example.com', ana.publicKey],
    ],
  );
  print('reply quotes: ${hello.id.substring(0, 8)}...');
  print('valid: ${invalidChatC7Reason(reply) == null}');

  // Malformed chats are rejected with a reason: blank content
  // and a `q` tag whose event id is not hex64.
  final blank = Event.create(ana, kind: kindChatC7, content: '   ');
  print('blank rejected: ${invalidChatC7Reason(blank)}');

  final badQuote = Event.create(
    ana,
    kind: kindChatC7,
    content: 'broken',
    tags: [
      ['q', 'not-hex'],
    ],
  );
  print('bad q rejected: ${invalidChatC7Reason(badQuote)}');
}
