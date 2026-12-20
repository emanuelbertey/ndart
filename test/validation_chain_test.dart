/// Guards by tag name (Event.tagNames): the
/// "wherever it appears" validators exit at once if their tag is not
/// there, without scanning the tags of every EVENT
/// (banco/bench_cadena_validacion.dart). Here it is verified that
/// the guard changes no rejection: malformed special
/// tag stays rejected, well-formed passes, and its own kind
/// is validated whole even without carrying the special tag.
import 'package:ndart/content_warning.dart';
import 'package:ndart/external_content.dart';
import 'package:ndart/emoji.dart';
import 'package:ndart/label.dart';
import 'package:ndart/event.dart';
import 'package:ndart/expiration.dart';
import 'package:ndart/imeta.dart';
import 'package:ndart/app_handler.dart';
import 'package:ndart/zap_target.dart';
import 'package:ndart/profile.dart';
import 'package:ndart/comment.dart';
import 'package:ndart/contacts.dart';
import 'package:ndart/lists.dart';
import 'package:ndart/repost.dart';
import 'package:ndart/protected.dart';
import 'package:ndart/zap.dart';
import 'package:ndart/nip44.dart';
import 'package:ndart/gift_wrap.dart';
import 'package:ndart/direct_message.dart';
import 'package:ndart/channel.dart';
import 'package:ndart/poll.dart';
import 'package:ndart/badge.dart';
import 'package:ndart/draft.dart';
import 'package:ndart/calendar.dart';
import 'package:ndart/wallet.dart';
import 'package:ndart/remote_signing.dart';
import 'dart:convert';
import 'package:test/test.dart';

final _hex = 'a' * 64;

Event _event(int kind, List<List<String>> tags, {String content = 'hola'}) =>
    Event(
      id: _hex,
      pubkey: _hex,
      createdAt: 1700000000,
      kind: kind,
      tags: tags,
      content: content,
      sig: 'b' * 128,
    );

void main() {
  test('tagNames gathers names without repeats, skips empty tag', () {
    final e = _event(1, [
      ['e', _hex],
      ['p', _hex],
      ['e', _hex],
      <String>[],
      ['t', 'tema'],
    ]);
    expect(e.tagNames, {'e', 'p', 't'});
    expect(e.hasTag('p'), isTrue);
    expect(e.hasTag('zap'), isFalse);
    // Cached: the same instance on the second read.
    expect(identical(e.tagNames, e.tagNames), isTrue);
  });

  test('common note without special tags passes the whole chain', () {
    final e = _event(1, [
      ['e', _hex],
      ['p', _hex],
      ['t', 'tema'],
    ]);
    expect(invalidZapReason(e), isNull);
    expect(invalidZapTargetReason(e), isNull);
    expect(invalidAppHandlerReason(e), isNull);
    expect(invalidImetaReason(e), isNull);
    expect(invalidExternalContentReason(e), isNull);
    expect(invalidProfileReason(e), isNull);
    expect(invalidEmojiReason(e), isNull);
    expect(invalidContentWarningReason(e), isNull);
    expect(invalidLabelReason(e), isNull);
    expect(isProtected(e), isFalse);
    expect(Expiration.fromEvent(e).error, isNull);
  });

  test('malformed special tag stays rejected in any kind', () {
    expect(
        invalidZapReason(_event(1, [
          ['zap', 'no-hex', 'wss://relay.example'],
        ])),
        isNotNull);
    expect(
        invalidZapTargetReason(_event(1, [
          ['goal', 'no-hex'],
        ])),
        isNotNull);
    expect(
        invalidAppHandlerReason(_event(1, [
          ['client', ''],
        ])),
        isNotNull);
    expect(
        invalidImetaReason(_event(1, [
          ['imeta', 'url https://example.com/a.jpg'],
        ])),
        isNotNull);
    expect(
        invalidExternalContentReason(_event(1, [
          ['i', 'isbn:9780765382030'],
        ])),
        isNotNull); // missing the companion k
    // Uppercase hashtag is accepted and indexed in
    // lowercase (nostr.watch audit, 0c7ef95).
    expect(
        invalidProfileReason(_event(1, [
          ['t', 'Mayúscula'],
        ])),
        isNull);
    expect(
        invalidProfileReason(_event(1, [
          ['r', 'no-es-url'],
        ])),
        isNotNull);
    expect(
        invalidEmojiReason(_event(1, [
          ['emoji', 'mal shortcode!', 'https://example.com/e.png'],
        ])),
        isNotNull);
    expect(
        invalidContentWarningReason(_event(1, [
          ['content-warning'],
          ['content-warning', 'otro'],
        ])),
        isNotNull);
    expect(
        invalidLabelReason(_event(1, [
          ['L', 'ugc'],
          ['l', 'tema'],
        ])),
        isNotNull); // l without L namespace mark
    expect(
        isProtected(_event(1, [
          ['-'],
        ])),
        isTrue);
    expect(
        Expiration.fromEvent(_event(1, [
          ['expiration', 'mañana'],
        ])).error,
        isNotNull);
  });

  test('well-formed special tag passes', () {
    expect(
        invalidZapReason(_event(1, [
          ['zap', _hex, 'wss://relay.example', '1'],
        ])),
        isNull);
    expect(
        invalidZapTargetReason(_event(1, [
          ['goal', _hex],
        ])),
        isNull);
    expect(
        invalidAppHandlerReason(_event(1, [
          ['client', 'mi-cliente'],
        ])),
        isNull);
    expect(
        invalidExternalContentReason(_event(1, [
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn'],
        ])),
        isNull);
    expect(
        invalidEmojiReason(_event(1, [
          ['emoji', 'ok', 'https://example.com/e.png'],
        ])),
        isNull);
    expect(
        invalidContentWarningReason(_event(1, [
          ['content-warning', 'spoiler'],
        ])),
        isNull);
    expect(
        invalidLabelReason(_event(1, [
          ['L', 'ugc'],
          ['l', 'tema', 'ugc'],
        ])),
        isNull);
    expect(
        Expiration.fromEvent(_event(1, [
          ['expiration', '1893456000'],
        ])).timestamp,
        1893456000);
  });

  test('hashtag: every \\s space rejects, the rest passes', () {
    // The exact RegExp \s set the manual scan
    // replaces (profile.dart): each one inside the hashtag
    // rejects; similar characters that are not \s pass.
    const spaces = [
      0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680, //
      0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006,
      0x2007, 0x2008, 0x2009, 0x200a, 0x2028, 0x2029, 0x202f,
      0x205f, 0x3000, 0xfeff,
    ];
    for (final c in spaces) {
      final tag = 'a${String.fromCharCode(c)}b';
      expect(
          invalidProfileReason(_event(1, [
            ['t', tag]
          ])),
          isNotNull,
          reason: 'U+${c.toRadixString(16)}');
    }
    for (final c in [0x00ad, 0x180e, 0x200b, 0x200c, 0x2060]) {
      final tag = 'a${String.fromCharCode(c)}b';
      expect(
          invalidProfileReason(_event(1, [
            ['t', tag]
          ])),
          isNull,
          reason: 'U+${c.toRadixString(16)}');
    }
    // The kind exceptions remain: 2003 t is a free
    // category and 30315 r is any URI.
    expect(
        invalidProfileReason(_event(2003, [
          ['t', 'con espacio']
        ])),
        isNull);
    expect(
        invalidProfileReason(_event(30315, [
          ['r', 'spotify:track:abc']
        ])),
        isNull);
  });

  test('its own kind is validated whole without the special tag', () {
    // 9041 without amount/relays, 1985 without l, 31989 without d: the
    // tag guard does not let them pass.
    expect(invalidZapTargetReason(_event(9041, [])), isNotNull);
    expect(
        invalidLabelReason(_event(1985, [
          ['e', _hex],
        ])),
        isNotNull);
    expect(invalidAppHandlerReason(_event(31989, [])), isNotNull);
    expect(invalidZapReason(_event(9735, [], content: '')), isNotNull);
    expect(invalidProfileReason(_event(0, [], content: 'no json')), isNotNull);
  });

  test('repost: one pass, same precedence and k shapes', () {
    final other = 'c' * 64;
    // Well-formed: kind 6 and kind 16 with a before k/p.
    expect(
        invalidRepostReason(_event(
            6,
            [
              ['e', _hex, 'wss://relay.example'],
              ['p', other],
              ['k', '1'],
            ],
            content: '')),
        isNull);
    expect(
        invalidRepostReason(_event(
            16,
            [
              ['a', '30023:$other:articulo'],
              ['e', _hex],
              ['k', '30023'],
              ['p', other],
            ],
            content: '')),
        isNull);
    // q wins over e, e over p, even if they come after.
    expect(
        invalidRepostReason(_event(
            6,
            [
              ['e', 'zz'],
              ['q', 'zz'],
            ],
            content: '')),
        contains('tag q'));
    expect(
        invalidRepostReason(_event(
            6,
            [
              ['p', 'zz'],
              ['e', 'zz'],
            ],
            content: '')),
        contains('tag e'));
    // k accepts the same as int.tryParse: +1 is 1, 0x10 is 16.
    expect(
        invalidRepostReason(_event(
            6,
            [
              ['e', _hex],
              ['k', '+1'],
            ],
            content: '')),
        isNull);
    expect(
        invalidRepostReason(_event(
            6,
            [
              ['e', _hex],
              ['k', '0x10'],
            ],
            content: '')),
        contains('k=16'));
    // q coordinate in a common note passes; broken q rejects.
    expect(
        invalidRepostReason(_event(1, [
          ['q', '30023:$other:articulo', 'wss://relay.example', other],
        ])),
        isNull);
    expect(
        invalidRepostReason(_event(1, [
          ['q', '30023:$other'],
        ])),
        contains('tag q'));
  });

  test('comment 1111: one pass, same precedence', () {
    final other = 'c' * 64;
    List<List<String>> top() => [
          ['E', _hex, 'wss://relay.example', other],
          ['K', '30023'],
          ['P', other],
          ['e', _hex, 'wss://relay.example', other],
          ['k', '30023'],
          ['p', other],
        ];
    // Well-formed: top-level E/e, coordinate A/a and external I/i.
    expect(invalidCommentReason(_event(1111, top())), isNull);
    expect(
        invalidCommentReason(_event(1111, [
          ['A', '30023:$other:articulo'],
          ['K', '30023'],
          ['P', other],
          ['a', '30023:$other:articulo'],
          ['k', '30023'],
          ['p', other],
        ])),
        isNull);
    expect(
        invalidCommentReason(_event(1111, [
          ['I', 'https://example.com/nota'],
          ['K', 'web'],
          ['i', 'https://example.com/nota'],
          ['k', 'web'],
        ])),
        isNull);
    // Blank content (Unicode spaces included) wins.
    expect(invalidCommentReason(_event(1111, top(), content: ' \u2003\t')),
        contains('sin contenido'));
    expect(
        invalidCommentReason(_event(1111, top(), content: '\u200b')), isNull);
    // The root is judged whole before the parent, however
    // the tags come: broken P wins over a scopeless parent.
    expect(
        invalidCommentReason(_event(1111, [
          ['P', 'zz'],
          ['E', _hex],
          ['K', '30023'],
        ])),
        contains('tag P'));
    // Duplicate scope counts even if one is valid.
    expect(
        invalidCommentReason(_event(1111, [
          ['A', '30023:$other:articulo'],
          ...top(),
        ])),
        contains('exactamente un ámbito raíz'));
    // Numeric K without leading zeros and up to 65535.
    for (final k in ['01', '65536', '99999', '+1', '1 ']) {
      final tags = top();
      tags[1] = ['K', k];
      expect(invalidCommentReason(_event(1111, tags)),
          contains('no es kind numérico'),
          reason: 'K=$k');
    }
    // Coordinate: the author comes from the coordinate itself.
    expect(
        invalidCommentReason(_event(1111, [
          ['A', '30023:$_hex:articulo'],
          ['K', '30023'],
          ['P', other],
          ['a', '30023:$_hex:articulo'],
          ['k', '30023'],
          ['p', other],
        ])),
        contains('no es el autor de la coordenada'));
  });

  test('contacts kind 3: hex64 and ws/wss hint without RegExp/Uri', () {
    final other = 'c' * 64;
    // Common list: hints with port/path, petname, empty content.
    expect(
        invalidContactsReason(_event(
            3,
            [
              ['p', _hex, 'wss://relay.example.com', 'amigo'],
              ['p', other, 'ws://localhost:7777/path?x=1'],
            ],
            content: '')),
        isNull);
    // Blank content with Unicode spaces passes without copying.
    expect(
        invalidContactsReason(_event(
            3,
            [
              ['p', _hex]
            ],
            content: ' \u00a0\ufeff')),
        isNull);
    // Legacy content with NBSP/BOM edges: trim as before.
    expect(
        invalidContactsReason(_event(
            3,
            [
              ['p', _hex]
            ],
            content: '\u00a0{"wss://relay.example.com":{"read":true}}\u00a0')),
        isNull);
    // Non-hex64 and repeated pubkey.
    expect(
        invalidContactsReason(_event(
            3,
            [
              ['p', 'A' * 64]
            ],
            content: '')),
        contains('no es pubkey'));
    expect(
        invalidContactsReason(_event(
            3,
            [
              ['p', _hex],
              ['p', _hex],
            ],
            content: '')),
        contains('repetida'));
    // Hints the fast path does not accept outright fall to
    // Uri.tryParse: same verdict as before (empty host and
    // http scheme reject; uppercase, port >65535 and
    // space in the host are accepted by tryParse, as before).
    for (final hint in [
      'wss://',
      'ws://:7777',
      'https://relay.example.com',
    ]) {
      expect(
          invalidContactsReason(_event(
              3,
              [
                ['p', _hex, hint]
              ],
              content: '')),
          contains('relay hint'),
          reason: hint);
    }
    for (final hint in [
      'WSS://relay.example.com',
      'wss://relay.example.com:99999',
      'wss://relay example.com',
    ]) {
      expect(
          invalidContactsReason(_event(
              3,
              [
                ['p', _hex, hint]
              ],
              content: '')),
          isNull,
          reason: hint);
    }
  });

  test('NIP-51 lists: items without RegExp and sets in one pass', () {
    final other = 'c' * 64;
    // Common mute: hex64 p/e, t without spaces, lowercase word.
    expect(
        invalidListReason(_event(
            10000,
            [
              ['p', _hex],
              ['e', other],
              ['t', 'tema'],
              ['word', 'spam'],
            ],
            content: '')),
        isNull);
    // Non-hex64 p (uppercase included) and t with space/NEL.
    expect(
        invalidListReason(_event(
            10000,
            [
              ['p', 'A' * 64]
            ],
            content: '')),
        contains('no es hex de 64'));
    for (final t in ['con espacio', '\u0085', '\u00a0']) {
      expect(
          invalidListReason(_event(
              10000,
              [
                ['t', t]
              ],
              content: '')),
          contains('no es hashtag'),
          reason: t.codeUnits.toString());
    }
    // word: ASCII and Unicode uppercase reject as before.
    for (final w in ['Spam', 'Ábc', ' ', '\u0085']) {
      expect(
          invalidListReason(_event(
              10000,
              [
                ['word', w]
              ],
              content: '')),
          contains('minúsculas'),
          reason: w);
    }
    // a coordinate: shapes int.tryParse accepted keep
    // passing (+30023), kind >65535 and broken pubkey reject.
    expect(
        invalidListReason(_event(
            10003,
            [
              ['a', '30023:$_hex:articulo'],
              ['a', '+30023:$other:'],
            ],
            content: '')),
        isNull);
    for (final a in ['65536:$_hex:d', '30023:${'A' * 64}:d', '30023:$_hex']) {
      expect(
          invalidListReason(_event(
              10003,
              [
                ['a', a]
              ],
              content: '')),
          contains('no es coordenada'),
          reason: a);
    }
    // Set: precedence d > duplicate title > item, as before.
    expect(
        invalidListReason(_event(
            30000,
            [
              ['p', 'zz'],
              ['title', 'T'],
              ['title', 'U'],
            ],
            content: '')),
        contains('exactamente un tag d'));
    expect(
        invalidListReason(_event(
            30000,
            [
              ['d', 'amigos'],
              ['p', 'zz'],
              ['title', 'T'],
              ['title', 'U'],
            ],
            content: '')),
        contains('title duplicado'));
    expect(
        invalidListReason(_event(
            30000,
            [
              ['d', 'amigos'],
              ['title', 'Amigos'],
              ['p', _hex],
              ['e', other],
            ],
            content: '')),
        contains('ítem e no va'));
    // Private items in plain text, with NBSP/BOM edges.
    expect(
        invalidListReason(_event(
            10000,
            [
              ['p', _hex]
            ],
            content: '\u00a0[["p","x"]]\ufeff')),
        contains('texto plano'));
    // Emoji set: scanned shortcode, dot rejects.
    expect(
        invalidListReason(_event(
            30030,
            [
              ['d', 'emojis'],
              ['emoji', 'gato_feliz+1', 'https://x.example/g.png'],
            ],
            content: '')),
        isNull);
    expect(
        invalidListReason(_event(
            30030,
            [
              ['d', 'emojis'],
              ['emoji', 'gato.feliz', 'https://x.example/g.png'],
            ],
            content: '')),
        contains('emoji sin shortcode'));
  });

  test('scanned NIP-44 payload: canonical passes, rest does not', () {
    String payload(int rawLength, {int version = 2}) {
      final raw = List<int>.filled(rawLength, 0);
      raw[0] = version;
      return base64.encode(raw);
    }

    // Without pad (99), pad 1 (131) and pad 2 (163): valid
    // padding lengths 32, 64 and 96.
    for (final rawLength in [99, 131, 163]) {
      expect(isValidNip44Payload(payload(rawLength)), isTrue,
          reason: 'raw $rawLength');
    }
    final ok = payload(99);
    expect(isValidNip44Payload(payload(99, version: 3)), isFalse);
    expect(isValidNip44Payload('#${ok.substring(1)}'), isFalse);
    expect(isValidNip44Payload(ok.replaceRange(10, 11, ' ')), isFalse);
    expect(isValidNip44Payload(ok.replaceRange(10, 11, '-')), isFalse);
    expect(isValidNip44Payload(ok.substring(0, ok.length - 1)), isFalse);
    expect(isValidNip44Payload('${ok}='), isFalse);
    // Bits the pad discards nonzero: not canonical.
    for (final rawLength in [131, 163]) {
      final p = payload(rawLength);
      final pad = p.endsWith('==') ? 2 : 1;
      final pos = p.length - pad - 1;
      expect(p[pos], 'A');
      expect(isValidNip44Payload(p.replaceRange(pos, pos + 1, 'B')), isFalse,
          reason: 'trailing bits raw $rawLength');
      // Without the pad it is not canonical either.
      expect(isValidNip44Payload(p.substring(0, p.length - pad)), isFalse);
    }
  });

  test('gift wrap 1059: hex64 and ws/wss hint without RegExp/Uri', () {
    final other = 'c' * 64;
    String payload(int rawLength) {
      final raw = List<int>.filled(rawLength, 0);
      raw[0] = 2;
      return base64.encode(raw);
    }

    final content = payload(99);
    // Common wrap: one recipient with hint, another without hint.
    expect(
        invalidGiftWrapReason(_event(
            1059,
            [
              ['p', _hex, 'wss://relay.example.com'],
              ['p', other],
            ],
            content: content)),
        isNull);
    // Seal 13 without tags passes; with tags rejects.
    expect(invalidGiftWrapReason(_event(13, [], content: content)), isNull);
    expect(
        invalidGiftWrapReason(_event(
            13,
            [
              ['p', _hex]
            ],
            content: content)),
        contains('tags'));
    // Non-hex64, repeated pubkey and without p.
    expect(
        invalidGiftWrapReason(_event(
            1059,
            [
              ['p', 'A' * 64]
            ],
            content: content)),
        contains('hex64'));
    expect(
        invalidGiftWrapReason(_event(
            1059,
            [
              ['p', _hex],
              ['p', _hex],
            ],
            content: content)),
        contains('repetido'));
    expect(invalidGiftWrapReason(_event(1059, [], content: content)),
        contains('sin tag p'));
    // Hints outside the common shape fall to Uri.tryParse:
    // same verdict as before (http and empty host
    // reject; uppercase and port >65535 accepted by
    // tryParse, as before).
    for (final hint in ['https://relay.example.com', 'wss://', '']) {
      expect(
          invalidGiftWrapReason(_event(
              1059,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          contains('relay hint'),
          reason: hint);
    }
    for (final hint in [
      'WSS://relay.example.com',
      'wss://relay.example.com:99999',
      'wss://relay example.com',
    ]) {
      expect(
          invalidGiftWrapReason(_event(
              1059,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          isNull,
          reason: hint);
    }
  });

  test('DM kind 4: scanned NIP-04 payload, hint without whitespace', () {
    String b64(int n, [int fill = 0]) =>
        base64.encode(List<int>.filled(n, fill));
    final iv = b64(16, 7);
    final content = '${b64(32, 5)}?iv=$iv';
    // Common: p with hint and e with hint.
    expect(
        invalidDirectMessageReason(_event(
            4,
            [
              ['p', _hex, 'wss://relay.example.com'],
              ['e', 'c' * 64, 'ws://localhost:7777'],
            ],
            content: content)),
        isNull);
    // Minimal: one AES block encrypted.
    expect(
        invalidDirectMessageReason(_event(
            4,
            [
              ['p', _hex]
            ],
            content: '${b64(16)}?iv=$iv')),
        isNull);
    // Broken payloads: without separator, second separator,
    // encrypted not a multiple of 16, iv of another length, without pad,
    // bits the pad discards nonzero, character outside
    // the alphabet.
    for (final bad in [
      b64(32),
      '${b64(32)}?iv=$iv?iv=$iv',
      '${b64(24)}?iv=$iv',
      '${b64(32)}?iv=${b64(15)}',
      '${b64(32)}?iv=${iv.replaceAll('=', '')}',
      '${b64(32)}?iv=${iv.replaceRange(21, 22, 'B')}',
      '${b64(32).replaceRange(3, 4, '-')}?iv=$iv',
      '${b64(32)}?iv=$iv ',
    ]) {
      expect(
          invalidDirectMessageReason(_event(
              4,
              [
                ['p', _hex]
              ],
              content: bad)),
          contains('payload'),
          reason: bad);
    }
    // Hint with whitespace rejects (in gift wrap the space
    // in the host is accepted by Uri.tryParse; in NIP-04 not).
    for (final hint in [
      'wss://relay example.com',
      'wss://relay.example.com/a b',
      'wss://relay.example.com/a\u00a0b',
      'https://relay.example.com',
    ]) {
      expect(
          invalidDirectMessageReason(_event(
              4,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          contains('relay hint'),
          reason: hint);
    }
    // Hint outside the common shape without whitespace falls to
    // Uri.tryParse: same verdict as before.
    for (final hint in [
      'WSS://relay.example.com',
      'wss://relay.example.com:99999',
    ]) {
      expect(
          invalidDirectMessageReason(_event(
              4,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          isNull,
          reason: hint);
    }
  });

  test('channel 40-44: tags without lists, scanned hex64 and hint', () {
    const hint = 'wss://relay.example.com';
    // Complete 42: root + reply + p, all with hint.
    expect(
        invalidChannelReason(_event(42, [
          ['e', _hex, hint, 'root'],
          ['e', 'c' * 64, hint, 'reply'],
          ['p', 'd' * 64, hint],
        ])),
        isNull);
    // Well-formed 41/43/44.
    expect(
        invalidChannelReason(_event(
            41,
            [
              ['e', _hex, hint]
            ],
            content: '{"name":"general"}')),
        isNull);
    expect(
        invalidChannelReason(_event(
            43,
            [
              ['e', _hex, hint]
            ],
            content: '')),
        isNull);
    expect(
        invalidChannelReason(_event(
            44,
            [
              ['p', _hex, hint]
            ],
            content: '{"reason":"spam"}')),
        isNull);
    // Precedence: structure before hex (two root with
    // broken id is still a structure error), hex before
    // reply==channel, reply==channel before broken p.
    expect(
        invalidChannelReason(_event(42, [
          ['e', 'zz', hint, 'root'],
          ['e', _hex, hint, 'root'],
        ])),
        contains('root'));
    expect(
        invalidChannelReason(_event(42, [
          ['e', _hex, hint, 'root'],
          ['e', _hex, hint, 'reply'],
          ['p', 'zz', hint],
        ])),
        contains('no puede ser el canal'));
    // Uppercase hex and https hint reject; hint outside
    // the common shape falls to Uri.tryParse as before.
    expect(
        invalidChannelReason(_event(42, [
          ['e', 'A' * 64, hint, 'root']
        ])),
        contains('hex64'));
    expect(
        invalidChannelReason(_event(42, [
          ['e', _hex, 'https://relay.example.com', 'root']
        ])),
        contains('relay hint'));
    expect(
        invalidChannelReason(_event(42, [
          ['e', _hex, 'WSS://relay.example.com', 'root']
        ])),
        isNull);
    // Whitespace-only content (including U+00A0/U+2003, from the
    // trim set) rejects in 42 and passes as without
    // reason in 43.
    expect(
        invalidChannelReason(_event(
            42,
            [
              ['e', _hex, '', 'root']
            ],
            content: '\u00a0\u2003')),
        contains('sin content'));
    expect(
        invalidChannelReason(_event(
            43,
            [
              ['e', _hex, hint]
            ],
            content: '\u00a0\u2003')),
        isNull);
    // Two p in 44 and zero e in 43 reject.
    expect(
        invalidChannelReason(_event(44, [
          ['p', _hex, hint],
          ['p', 'c' * 64, hint],
        ])),
        contains('exactamente un tag p'));
    expect(invalidChannelReason(_event(43, [])),
        contains('exactamente un tag e'));
  });

  test('poll 1068/1018: precedences and scans without RegExp', () {
    const hint = 'wss://relay.example.com';
    // Complete valid poll and minimal.
    expect(
        invalidPollReason(_event(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b2', 'No'],
          ['relay', hint],
          ['polltype', 'multiplechoice'],
          ['endsAt', '1700000100'],
        ])),
        isNull);
    expect(
        invalidPollReason(_event(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b', 'No'],
        ])),
        isNull);
    // Precedence: fewer than two options wins against a
    // broken option; options wins against broken relay even if
    // the relay comes first; duplicate endsAt wins
    // against the first broken endsAt.
    expect(
        invalidPollReason(_event(1068, [
          ['option', 'a-b', 'Sí'],
        ])),
        contains('al menos dos'));
    expect(
        invalidPollReason(_event(1068, [
          ['relay', 'https://relay.example.com'],
          ['option', 'a', 'Sí'],
          ['option', 'a', 'Otra'],
        ])),
        contains('repetido'));
    expect(
        invalidPollReason(_event(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b', 'No'],
          ['endsAt', 'ayer'],
          ['endsAt', '1700000100'],
        ])),
        contains('más de un tag endsAt'));
    // Option id with hyphen/unicode/line break rejects; relay
    // outside the common shape falls to Uri.tryParse as
    // before (uppercase in the scheme passes, https does not).
    expect(
        invalidPollReason(_event(1068, [
          ['option', 'á', 'Sí'],
          ['option', 'b', 'No'],
        ])),
        contains('alfanumérico'));
    expect(
        invalidPollReason(_event(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b', 'No'],
          ['relay', 'WSS://relay.example.com'],
        ])),
        isNull);
    // Whitespace-only question (U+00A0/U+2003, from the
    // trim set) rejects.
    expect(
        invalidPollReason(_event(
            1068,
            [
              ['option', 'a', 'Sí'],
              ['option', 'b', 'No'],
            ],
            content: '\u00a0\u2003')),
        contains('sin pregunta'));
    // Valid response with hint, without hint and with several
    // response; duplicate e, uppercase hex, https hint
    // and broken response reject.
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['e', _hex, hint],
              ['response', 'a'],
            ],
            content: '')),
        isNull);
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['response', 'a'],
              ['response', 'b'],
              ['e', _hex],
            ],
            content: '')),
        isNull);
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['e', _hex],
              ['e', _hex],
              ['response', 'a'],
            ],
            content: '')),
        contains('exactamente un tag e'));
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['e', 'A' * 64],
              ['response', 'a'],
            ],
            content: '')),
        contains('exactamente un tag e'));
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['e', _hex, 'https://relay.example.com'],
              ['response', 'a'],
            ],
            content: '')),
        contains('relay hint'));
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['e', _hex],
              ['response', 'a-b'],
            ],
            content: '')),
        contains('alfanumérico'));
    expect(
        invalidPollReason(_event(
            1018,
            [
              ['e', _hex],
            ],
            content: '')),
        contains('sin tag response'));
  });

  test('NIP-58 badges: tags without lists, scanned urls and ids', () {
    final coord = '30009:$_hex:gold';
    // Complete well-formed definition.
    expect(
        invalidBadgeReason(_event(30009, [
          ['d', 'gold'],
          ['name', 'Gold'],
          ['description', 'Brilla'],
          ['image', 'https://example.com/badge.png', '1024x1024'],
          ['thumb', 'https://example.com/thumb.png', '256x256'],
        ])),
        isNull);
    // Image wins against thumb even if the thumb comes first.
    expect(
        invalidBadgeReason(_event(30009, [
          ['thumb', 'mal'],
          ['image', 'https://example.com/i.png'],
          ['d', 'gold'],
        ])),
        contains('tag thumb'));
    expect(
        invalidBadgeReason(_event(30009, [
          ['thumb', 'https://example.com/t.png', '0x10'],
          ['image', 'mal'],
          ['d', 'gold'],
        ])),
        contains('tag image'));
    // Duplicate image wins against the broken URL.
    expect(
        invalidBadgeReason(_event(30009, [
          ['d', 'gold'],
          ['image', 'mal'],
          ['image', 'https://example.com/i.png'],
        ])),
        contains('image duplicado'));
    // Blank name (including Unicode whitespace) and duplicate.
    expect(
        invalidBadgeReason(_event(30009, [
          ['d', 'gold'],
          ['name', '\u00a0'],
        ])),
        contains('name vacío'));
    expect(
        invalidBadgeReason(_event(30009, [
          ['d', 'gold'],
          ['description', ''],
          ['name', 'x'],
          ['name', 'y'],
        ])),
        contains('name duplicado'));
    // Dimensions with leading zero do not pass; without dimensions yes.
    expect(
        invalidBadgeReason(_event(30009, [
          ['d', 'gold'],
          ['image', 'https://example.com/i.png', '01x10'],
        ])),
        contains('dimensiones'));
    expect(
        invalidBadgeReason(_event(30009, [
          ['d', 'gold'],
          ['image', 'https://example.com/i.png', ''],
        ])),
        isNull);
    // Award: own issuer, p with hint; another issuer no.
    expect(
        invalidBadgeReason(_event(8, [
          ['a', coord, 'wss://relay.example.com'],
          ['p', 'b' * 64, 'wss://relay.example.com'],
        ])),
        isNull);
    expect(
        invalidBadgeReason(_event(8, [
          ['a', '30009:${'b' * 64}:gold'],
          ['p', 'b' * 64],
        ])),
        contains('solo lo firma el emisor'));
    expect(
        invalidBadgeReason(_event(8, [
          ['a', coord],
          ['p', 'b' * 64, 'https://relay.example.com'],
        ])),
        contains('relay hint del tag p'));
    expect(
        invalidBadgeReason(_event(8, [
          ['a', coord],
          ['p', 'B' * 64],
        ])),
        contains('no es pubkey hex64'));
    // Profile: a+e pairs, whole set only in 10008, orphans no.
    expect(
        invalidBadgeReason(_event(10008, [
          ['a', coord, 'wss://relay.example.com'],
          ['e', 'b' * 64, 'wss://relay.example.com'],
          ['a', '30008:$_hex:set1'],
        ])),
        isNull);
    expect(
        invalidBadgeReason(_event(30008, [
          ['a', '30008:$_hex:set1'],
        ])),
        contains('no es coordenada 30009'));
    expect(
        invalidBadgeReason(_event(10008, [
          ['a', coord],
          ['a', '30008:$_hex:set1'],
        ])),
        contains('sin su e de premio'));
    expect(
        invalidBadgeReason(_event(10008, [
          ['e', 'b' * 64],
        ])),
        contains('sin su a de definición'));
    expect(
        invalidBadgeReason(_event(10008, [
          ['a', coord],
          ['e', 'b' * 64],
          ['a', '30009:$_hex:silver'],
          ['e', 'b' * 64],
        ])),
        contains('premio e repetido'));
  });

  test('NIP-37 drafts: tags without lists, scanned k and coordinate', () {
    final payload = 'Ag${'A' * 130}'; // valid minimal NIP-44 v2
    // 31234: unique d + required k; empty content = deleted.
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['d', 'borrador-1'],
              ['k', '1'],
            ],
            content: '')),
        isNull);
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['d', 'borrador-1'],
              ['k', '1'],
            ],
            content: payload)),
        isNull);
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['k', '1'],
            ],
            content: '')),
        contains('exactamente un tag d'));
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['d', 'x'],
              ['d', 'y'],
              ['k', '1'],
            ],
            content: '')),
        contains('exactamente un tag d'));
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['d', 'x'],
            ],
            content: '')),
        contains('sin tag k'));
    // k: canonical 0..65535, never 31234, without repeats.
    for (final bad in ['01', '31234', '65536', '-1', ' 1', '']) {
      expect(
          invalidDraftReason(_event(
              31234,
              [
                ['d', 'x'],
                ['k', bad],
              ],
              content: '')),
          contains('no es un kind válido'),
          reason: 'k="$bad"');
    }
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['d', 'x'],
              ['k', '1'],
              ['k', '2'],
              ['k', '1'],
            ],
            content: '')),
        contains('tag k repetido'));
    expect(
        invalidDraftReason(_event(
            31234,
            [
              ['d', 'x'],
              ['k', '0'],
              ['k', '65535'],
            ],
            content: 'texto plano')),
        contains('sin payload NIP-44'));
    // 1234: a to own 31234, optional ws(s) hint, optional k.
    expect(
        invalidDraftReason(_event(
            1234,
            [
              ['a', '31234:$_hex:borrador-1', 'wss://relay.example.com'],
              ['k', '1'],
            ],
            content: payload)),
        isNull);
    expect(
        invalidDraftReason(_event(
            1234,
            [
              ['a', '31234:${'b' * 64}:borrador-1'],
            ],
            content: payload)),
        contains('borrador ajeno'));
    expect(
        invalidDraftReason(_event(
            1234,
            [
              ['a', '31234:$_hex:'],
            ],
            content: payload)),
        contains('debe ser "31234:<pubkey>:<d>"'));
    // Very short coordinate: rejection reason, not exception.
    expect(
        invalidDraftReason(_event(
            1234,
            [
              ['a', 'x'],
            ],
            content: payload)),
        contains('debe ser "31234:<pubkey>:<d>"'));
    expect(
        invalidDraftReason(_event(
            1234,
            [
              ['a', '31234:$_hex:d1', 'https://relay.example.com'],
            ],
            content: payload)),
        contains('hint de relay'));
    // 10013: only -, nonce, expiration public.
    expect(
        invalidDraftReason(_event(
            10013,
            [
              ['nonce', 'abc'],
              ['expiration', '1799999999'],
            ],
            content: payload)),
        isNull);
    expect(
        invalidDraftReason(_event(
            10013,
            [
              ['relay', 'wss://relay.example.com'],
            ],
            content: payload)),
        contains('sin tags públicos'));
  });

  test('NIP-52 calendar: one pass, scanned dates/tzid/geohash', () {
    final hex2 = 'b' * 64;
    // Complete well-formed 31923.
    expect(
        invalidCalendarReason(_event(31923, [
          ['d', 'ev1'],
          ['title', 'Cumple'],
          ['image', 'https://example.com/i.png'],
          ['g', 'u4pruydqqvj'],
          ['location', 'Casa'],
          ['t', 'cumple'],
          ['r', 'https://example.com/rsvp'],
          ['p', hex2, 'wss://relay.example.com'],
          ['a', '31924:$hex2:cal1', 'wss://relay.example.com'],
          ['start', '1700000000'],
          ['end', '1700086400'],
          ['start_tzid', 'America/Montevideo'],
          ['end_tzid', 'America/Montevideo'],
          ['D', '19675'],
          ['D', '19676'],
        ])),
        isNull);
    // 31922: real date, leap year and exclusive end.
    expect(
        invalidCalendarReason(_event(31922, [
          ['d', 'ev1'],
          ['name', 'Viejo'],
          ['start', '2024-02-29'],
          ['end', '2024-03-01'],
        ])),
        isNull);
    for (final bad in ['2023-02-29', '1900-02-29', '2026-13-01', '2026-1-1']) {
      expect(
          invalidCalendarReason(_event(31922, [
            ['d', 'ev1'],
            ['title', 'T'],
            ['start', bad],
          ])),
          contains('fecha ISO'),
          reason: 'start="$bad"');
    }
    // Precedence: d before title, image before g,
    // location before t/r/p/a, a before start/D.
    expect(
        invalidCalendarReason(_event(31922, [
          ['title', ' '],
        ])),
        contains('exactamente un tag d'));
    expect(
        invalidCalendarReason(_event(31922, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['g', 'aio'],
          ['image', 'ftp://example.com/i.png'],
          ['start', '2026-12-20'],
        ])),
        contains('tag image'));
    expect(
        invalidCalendarReason(_event(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['t', 'con espacio'],
          ['location', ''],
          ['start', '1700000000'],
          ['D', '19675'],
        ])),
        contains('tag location'));
    expect(
        invalidCalendarReason(_event(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['a', '31922:$hex2:ev'],
          ['start', 'no-es-unix'],
        ])),
        contains('tag a de kind 31923'));
    // tzid, unix y D.
    expect(
        invalidCalendarReason(_event(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['start', '1700000000'],
          ['start_tzid', 'America//Montevideo'],
          ['D', '19675'],
        ])),
        contains('identificador IANA'));
    expect(
        invalidCalendarReason(_event(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['start', '1700000000'],
          ['end', '1700086400'],
          ['D', '19676'],
        ])),
        contains('no cubre el día de start'));
    expect(
        invalidCalendarReason(_event(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['start', '1700000000'],
          ['D', '19675'],
          ['D', '19675'],
        ])),
        contains('tag D repetido'));
    // Coordinate with kind in shapes int.tryParse accepts.
    expect(
        invalidCalendarReason(_event(31922, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['a', '+31924:$hex2:cal'],
          ['start', '2026-12-20'],
        ])),
        isNull);
    // 31924 collection and 31925 RSVP.
    expect(
        invalidCalendarReason(_event(31924, [
          ['d', 'cal1'],
          ['title', 'Mi calendario'],
          ['a', '31922:$hex2:ev1', 'wss://relay.example.com'],
          ['a', '31923:$hex2:ev2'],
        ])),
        isNull);
    expect(
        invalidCalendarReason(_event(31924, [
          ['d', 'cal1'],
          ['title', 'Mi calendario'],
          ['a', '31924:$hex2:otra'],
        ])),
        contains('coordenada 31922/31923'));
    expect(
        invalidCalendarReason(_event(31925, [
          ['d', 'rsvp1'],
          ['status', 'accepted'],
          ['fb', 'busy'],
          ['a', '31922:$hex2:ev1', 'wss://relay.example.com'],
          ['e', _hex, 'wss://relay.example.com'],
          ['p', hex2, 'wss://relay.example.com'],
        ])),
        isNull);
    expect(
        invalidCalendarReason(_event(31925, [
          ['d', 'rsvp1'],
          ['status', 'accepted'],
          ['a', '31922:$hex2:ev1'],
          ['p', _hex],
        ])),
        contains('autor del evento'));
  });

  test('scanned NIP-47 wallet: tokens, hints and payload the same', () {
    final hex2 = 'b' * 64;
    final hex3 = '0123456789abcdef' * 4;
    String nip04(int bytes) => '${base64.encode(List<int>.filled(bytes, 7))}'
        '?iv=${base64.encode(List<int>.filled(16, 3))}';
    // Complete valid info; repeats before shape, and
    // spacing before repeats (original precedence).
    expect(
        invalidWalletReason(_event(
            13194,
            [
              ['encryption', 'nip44_v2 nip04'],
              ['extensions', '02 03'],
              ['alt', 'wallet'],
            ],
            content: 'pay_invoice get_balance')),
        isNull);
    expect(
        invalidWalletReason(
            _event(13194, const [], content: 'pay_invoice  pay_invoice')),
        contains('separados por un espacio'));
    expect(invalidWalletReason(_event(13194, const [], content: 'Bad Bad')),
        contains('tokens repetidos'));
    expect(
        invalidWalletReason(_event(
            13194,
            [
              ['encryption', 'nip44']
            ],
            content: 'pay_invoice')),
        contains('esquema de cifrado desconocido'));
    expect(
        invalidWalletReason(_event(
            13194,
            [
              ['extensions', '2']
            ],
            content: 'pay_invoice')),
        contains('token inválido: 2'));
    // More than 32 tokens: repeat at the end still caught.
    final many = [for (var i = 0; i < 40; i++) 'tok$i'].join(' ');
    expect(
        invalidWalletReason(_event(13194, const [], content: many)), isNull);
    expect(invalidWalletReason(_event(13194, const [], content: '$many tok0')),
        contains('tokens repetidos'));
    // NIP-04 request with valid hint; hint with space in the
    // path stays rejected (the whitespace prohibition is
    // NIP-47 own, not the shared scanner).
    expect(
        invalidWalletReason(_event(
            23194,
            [
              ['p', hex2, 'wss://relay.example.com'],
              ['encryption', 'nip04'],
            ],
            content: nip04(128))),
        isNull);
    expect(
        invalidWalletReason(_event(
            23194,
            [
              ['p', hex2, 'wss://relay.example.com/a b'],
            ],
            content: nip04(128))),
        contains('relay hint de p'));
    // Response without scheme: canonical NIP-04 passes, with
    // non-canonical padding bits it does not.
    expect(
        invalidWalletReason(_event(
            23195,
            [
              ['p', hex2],
              ['e', hex3, 'wss://relay.example.com', hex2],
            ],
            content: nip04(128))),
        isNull);
    final nonCanonical = '${base64.encode(List<int>.filled(31, 7))}B'
        '?iv=${base64.encode(List<int>.filled(16, 3))}';
    expect(
        invalidWalletReason(_event(
            23195,
            [
              ['p', hex2],
              ['e', hex3],
            ],
            content: nonCanonical)),
        contains('sin payload nip04 válido'));
  });

  test('remote signing NIP-46: scanned hint, whitespace the same', () {
    final hex2 = 'b' * 64;
    final raw = List<int>.filled(99, 0);
    raw[0] = 2;
    final payload = base64.encode(raw);
    // Common hint and with port/path pass; uppercase and host
    // in brackets fall to the usual Uri path.
    for (final hint in [
      'wss://relay.example.com',
      'ws://relay.example.com:7777/nostr',
      'WSS://Relay.Example.COM/Path',
      'wss://[::1]:7777',
      // Port >65535: Uri.tryParse accepted it and it stays
      // accepted by the fallback, same as before.
      'wss://relay.example.com:65536',
    ]) {
      expect(
          invalidRemoteSigningReason(_event(
              24133,
              [
                ['p', hex2, hint]
              ],
              content: payload)),
          isNull,
          reason: hint);
    }
    // Whitespace anywhere stays rejected (the
    // prohibition is this validator own, not the
    // shared scanner), same as non-ws(s) scheme.
    for (final hint in [
      'wss://relay.example.com/a b',
      'wss://relay.example.com/a\tb',
      'wss://relay.example.com/\u00a0',
      ' https://relay.example.com',
      'https://relay.example.com',
      'wss://',
    ]) {
      expect(
          invalidRemoteSigningReason(_event(
              24133,
              [
                ['p', hex2, hint]
              ],
              content: payload)),
          contains('relay hint de p'),
          reason: hint);
    }
    // Without hint, with routing tags, passes; p to the author himself and
    // foreign tag stay rejected with the same reason.
    expect(
        invalidRemoteSigningReason(_event(
            24133,
            [
              ['expiration', '1899999999'],
              ['p', hex2],
            ],
            content: payload)),
        isNull);
    expect(
        invalidRemoteSigningReason(_event(
            24133,
            [
              ['p', _hex]
            ],
            content: payload)),
        contains('propio autor'));
    expect(
        invalidRemoteSigningReason(_event(
            24133,
            [
              ['t', 'x'],
              ['p', hex2],
            ],
            content: payload)),
        contains('solo va el'));
  });
}
