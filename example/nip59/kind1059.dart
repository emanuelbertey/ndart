// NIP-59, kind 1059: gift wrap.
//
// A gift wrap hides who wrote a message and what it says.
// Three layers, NIP-44 encryption on the outer two:
//
//   rumor  the real message, unsigned (here a kind 14 DM)
//   seal   kind 13, signed by the real author, tags always
//          empty, content is the rumor encrypted for the
//          recipient
//   wrap   kind 1059, signed by a throwaway key, a `p` tag
//          to the recipient, content is the seal encrypted
//          for the recipient
//
// A relay only sees the wrap: a random-looking author, one
// recipient and an opaque payload. ndart serves kind 1059
// only to its NIP-42 authenticated recipient, and its
// ephemeral twin kind 21059 only live, never stored.
//
// This example builds a real wrap, checks its shape with
// motivoGiftWrapInvalido (the same validation the relay
// runs), then opens both layers as the recipient would.
//
// Run it from the package root:
//
//   dart run example/nip59/kind1059.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/gift_wrap.dart';
import 'package:ndart/nip44.dart';

void main() {
  final ana = ClavesNostr.generar(); // recipient
  final beto = ClavesNostr.generar(); // real author
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // Rumor: the unsigned inner message.
  final rumor = Evento.crear(
    beto,
    kind: 14,
    content: 'hello ana',
    createdAt: now,
    tags: [
      ['p', ana.publica],
    ],
  ).aJson()
    ..remove('sig');

  // Seal: kind 13, signed by Beto, no tags, rumor encrypted
  // for Ana. Timestamps are randomized in real clients so
  // the layers cannot be correlated by time.
  final seal = Evento.crear(
    beto,
    kind: 13,
    content: cifrarParaNip44(jsonEncode(rumor), beto.privada, ana.publica),
    createdAt: now - 3600,
  );

  // Wrap: kind 1059 from a throwaway key, `p` tag to Ana,
  // seal encrypted for her.
  final throwaway = ClavesNostr.generar();
  final wrap = Evento.crear(
    throwaway,
    kind: 1059,
    content: cifrarParaNip44(
        jsonEncode(seal.aJson()), throwaway.privada, ana.publica),
    createdAt: now - 7200,
    tags: [
      ['p', ana.publica],
    ],
  );

  print('wrap kind: ${wrap.kind}, gift wrap: ${esGiftWrap(wrap.kind)}');
  print(
      'wrap author is the throwaway key: ${wrap.pubkey == throwaway.publica}');
  final recipients = destinatariosGiftWrap(wrap);
  print(
      'recipients: ${recipients.length == 1 && recipients.single == ana.publica ? 'ana only' : 'unexpected'}');
  print('relay shape check: ${motivoGiftWrapInvalido(wrap) ?? 'valid'}');
  print('seal shape check: ${motivoGiftWrapInvalido(seal) ?? 'valid'}');

  // Ana opens the wrap, then the seal, and reaches the rumor.
  final openedSeal =
      jsonDecode(descifrarDeNip44(wrap.content, ana.privada, wrap.pubkey))
          as Map;
  print('seal kind: ${openedSeal['kind']}, tags: ${openedSeal['tags']}');
  print('seal author is beto: ${openedSeal['pubkey'] == beto.publica}');
  final openedRumor = jsonDecode(descifrarDeNip44(
      openedSeal['content'] as String, ana.privada, beto.publica)) as Map;
  print(
      'rumor kind: ${openedRumor['kind']}, content: ${openedRumor['content']}');
}
