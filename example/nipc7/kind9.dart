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
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final ana = ClavesNostr.generar();
  final beto = ClavesNostr.generar();

  // A chat message in the "general" channel.
  final hello =
      Evento.crear(ana, kind: kindChatC7, content: 'hello chat', tags: [
    ['h', 'general'],
  ]);
  print('message kind ${hello.kind}: ${hello.content}');
  print('valid: ${motivoChatC7Invalido(hello) == null}');

  // A reply quoting the parent message with a `q` tag.
  final reply = Evento.crear(beto, kind: kindChatC7, content: 'hi ana', tags: [
    ['h', 'general'],
    ['q', hello.id, 'wss://relay.example.com', ana.publica],
  ]);
  print('reply quotes: ${hello.id.substring(0, 8)}...');
  print('valid: ${motivoChatC7Invalido(reply) == null}');

  // Malformed chats are rejected with a reason: blank content
  // and a `q` tag whose event id is not hex64.
  final blank = Evento.crear(ana, kind: kindChatC7, content: '   ');
  print('blank rejected: ${motivoChatC7Invalido(blank)}');

  final badQuote =
      Evento.crear(ana, kind: kindChatC7, content: 'broken', tags: [
    ['q', 'not-hex'],
  ]);
  print('bad q rejected: ${motivoChatC7Invalido(badQuote)}');
}
