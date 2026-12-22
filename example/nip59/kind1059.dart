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
// invalidGiftWrapReason (the same validation the relay
// runs), then opens both layers as the recipient would.
//
// Run it from the package root:
//
//   dart run example/nip59/kind1059.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/gift_wrap.dart';
import 'package:ndart/nip44.dart';

void main() {
  final ana = NostrKeys.generate(); // recipient
  final beto = NostrKeys.generate(); // real author
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // Rumor: the unsigned inner message.
  final rumor = Event.create(
    beto,
    kind: 14,
    content: 'hello ana',
    createdAt: now,
    tags: [
      ['p', ana.publicKey],
    ],
  ).toJson()..remove('sig');

  // Seal: kind 13, signed by Beto, no tags, rumor encrypted
  // for Ana. Timestamps are randomized in real clients so
  // the layers cannot be correlated by time.
  final seal = Event.create(
    beto,
    kind: 13,
    content: encryptForNip44(jsonEncode(rumor), beto.privateKey, ana.publicKey),
    createdAt: now - 3600,
  );

  // Wrap: kind 1059 from a throwaway key, `p` tag to Ana,
  // seal encrypted for her.
  final throwaway = NostrKeys.generate();
  final wrap = Event.create(
    throwaway,
    kind: 1059,
    content: encryptForNip44(
      jsonEncode(seal.toJson()),
      throwaway.privateKey,
      ana.publicKey,
    ),
    createdAt: now - 7200,
    tags: [
      ['p', ana.publicKey],
    ],
  );

  print('wrap kind: ${wrap.kind}, gift wrap: ${isGiftWrap(wrap.kind)}');
  print(
    'wrap author is the throwaway key: ${wrap.pubkey == throwaway.publicKey}',
  );
  final recipients = giftWrapRecipients(wrap);
  print(
    'recipients: ${recipients.length == 1 && recipients.single == ana.publicKey ? 'ana only' : 'unexpected'}',
  );
  print('relay shape check: ${invalidGiftWrapReason(wrap) ?? 'valid'}');
  print('seal shape check: ${invalidGiftWrapReason(seal) ?? 'valid'}');

  // Ana opens the wrap, then the seal, and reaches the rumor.
  final openedSeal =
      jsonDecode(decryptFromNip44(wrap.content, ana.privateKey, wrap.pubkey))
          as Map;
  print('seal kind: ${openedSeal['kind']}, tags: ${openedSeal['tags']}');
  print('seal author is beto: ${openedSeal['pubkey'] == beto.publicKey}');
  final openedRumor =
      jsonDecode(
            decryptFromNip44(
              openedSeal['content'] as String,
              ana.privateKey,
              beto.publicKey,
            ),
          )
          as Map;
  print(
    'rumor kind: ${openedRumor['kind']}, content: ${openedRumor['content']}',
  );
}
