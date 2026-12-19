/// Guardas por nombre de tag (Event.tagNames): los
/// validadores "donde aparezca" salen enseguida si su tag no
/// está, sin escanear los tags de cada EVENT
/// (banco/bench_cadena_validacion.dart). Acá se verifica que
/// la guarda no cambia ningún rechazo: tag especial mal
/// formado sigue rechazado, bien formado pasa, y el kind
/// propio se valida entero aunque no traiga el tag especial.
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

Event _evento(int kind, List<List<String>> tags, {String content = 'hola'}) =>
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
  test('tagNames junta nombres sin repetir, salta tag vacío', () {
    final e = _evento(1, [
      ['e', _hex],
      ['p', _hex],
      ['e', _hex],
      <String>[],
      ['t', 'tema'],
    ]);
    expect(e.tagNames, {'e', 'p', 't'});
    expect(e.hasTag('p'), isTrue);
    expect(e.hasTag('zap'), isFalse);
    // Cacheado: la misma instancia en la segunda lectura.
    expect(identical(e.tagNames, e.tagNames), isTrue);
  });

  test('nota común sin tags especiales pasa toda la cadena', () {
    final e = _evento(1, [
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

  test('tag especial mal formado sigue rechazado en cualquier kind', () {
    expect(
        invalidZapReason(_evento(1, [
          ['zap', 'no-hex', 'wss://relay.example'],
        ])),
        isNotNull);
    expect(
        invalidZapTargetReason(_evento(1, [
          ['goal', 'no-hex'],
        ])),
        isNotNull);
    expect(
        invalidAppHandlerReason(_evento(1, [
          ['client', ''],
        ])),
        isNotNull);
    expect(
        invalidImetaReason(_evento(1, [
          ['imeta', 'url https://example.com/a.jpg'],
        ])),
        isNotNull);
    expect(
        invalidExternalContentReason(_evento(1, [
          ['i', 'isbn:9780765382030'],
        ])),
        isNotNull); // falta el k compañero
    // Hashtag con mayúscula se acepta y se indexa en
    // minúsculas (auditoría nostr.watch, 0c7ef95).
    expect(
        invalidProfileReason(_evento(1, [
          ['t', 'Mayúscula'],
        ])),
        isNull);
    expect(
        invalidProfileReason(_evento(1, [
          ['r', 'no-es-url'],
        ])),
        isNotNull);
    expect(
        invalidEmojiReason(_evento(1, [
          ['emoji', 'mal shortcode!', 'https://example.com/e.png'],
        ])),
        isNotNull);
    expect(
        invalidContentWarningReason(_evento(1, [
          ['content-warning'],
          ['content-warning', 'otro'],
        ])),
        isNotNull);
    expect(
        invalidLabelReason(_evento(1, [
          ['L', 'ugc'],
          ['l', 'tema'],
        ])),
        isNotNull); // l sin marca del namespace L
    expect(
        isProtected(_evento(1, [
          ['-'],
        ])),
        isTrue);
    expect(
        Expiration.fromEvent(_evento(1, [
          ['expiration', 'mañana'],
        ])).error,
        isNotNull);
  });

  test('tag especial bien formado pasa', () {
    expect(
        invalidZapReason(_evento(1, [
          ['zap', _hex, 'wss://relay.example', '1'],
        ])),
        isNull);
    expect(
        invalidZapTargetReason(_evento(1, [
          ['goal', _hex],
        ])),
        isNull);
    expect(
        invalidAppHandlerReason(_evento(1, [
          ['client', 'mi-cliente'],
        ])),
        isNull);
    expect(
        invalidExternalContentReason(_evento(1, [
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn'],
        ])),
        isNull);
    expect(
        invalidEmojiReason(_evento(1, [
          ['emoji', 'ok', 'https://example.com/e.png'],
        ])),
        isNull);
    expect(
        invalidContentWarningReason(_evento(1, [
          ['content-warning', 'spoiler'],
        ])),
        isNull);
    expect(
        invalidLabelReason(_evento(1, [
          ['L', 'ugc'],
          ['l', 'tema', 'ugc'],
        ])),
        isNull);
    expect(
        Expiration.fromEvent(_evento(1, [
          ['expiration', '1893456000'],
        ])).timestamp,
        1893456000);
  });

  test('hashtag: todo espacio de \\s rechaza, el resto pasa', () {
    // El conjunto exacto del RegExp \s que el escaneo manual
    // reemplaza (profile.dart): cada uno dentro del hashtag
    // rechaza; caracteres parecidos que no son \s pasan.
    const espacios = [
      0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680, //
      0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006,
      0x2007, 0x2008, 0x2009, 0x200a, 0x2028, 0x2029, 0x202f,
      0x205f, 0x3000, 0xfeff,
    ];
    for (final c in espacios) {
      final tag = 'a${String.fromCharCode(c)}b';
      expect(
          invalidProfileReason(_evento(1, [
            ['t', tag]
          ])),
          isNotNull,
          reason: 'U+${c.toRadixString(16)}');
    }
    for (final c in [0x00ad, 0x180e, 0x200b, 0x200c, 0x2060]) {
      final tag = 'a${String.fromCharCode(c)}b';
      expect(
          invalidProfileReason(_evento(1, [
            ['t', tag]
          ])),
          isNull,
          reason: 'U+${c.toRadixString(16)}');
    }
    // Las excepciones de kind siguen: 2003 t es categoría
    // libre y 30315 r es cualquier URI.
    expect(
        invalidProfileReason(_evento(2003, [
          ['t', 'con espacio']
        ])),
        isNull);
    expect(
        invalidProfileReason(_evento(30315, [
          ['r', 'spotify:track:abc']
        ])),
        isNull);
  });

  test('el kind propio se valida entero sin el tag especial', () {
    // 9041 sin amount/relays, 1985 sin l, 31989 sin d: la
    // guarda por tag no los deja pasar.
    expect(invalidZapTargetReason(_evento(9041, [])), isNotNull);
    expect(
        invalidLabelReason(_evento(1985, [
          ['e', _hex],
        ])),
        isNotNull);
    expect(invalidAppHandlerReason(_evento(31989, [])), isNotNull);
    expect(invalidZapReason(_evento(9735, [], content: '')), isNotNull);
    expect(invalidProfileReason(_evento(0, [], content: 'no json')), isNotNull);
  });

  test('repost: una pasada, misma precedencia y formas de k', () {
    final otro = 'c' * 64;
    // Bien formado: kind 6 y kind 16 con a antes que k/p.
    expect(
        invalidRepostReason(_evento(
            6,
            [
              ['e', _hex, 'wss://relay.example'],
              ['p', otro],
              ['k', '1'],
            ],
            content: '')),
        isNull);
    expect(
        invalidRepostReason(_evento(
            16,
            [
              ['a', '30023:$otro:articulo'],
              ['e', _hex],
              ['k', '30023'],
              ['p', otro],
            ],
            content: '')),
        isNull);
    // q manda sobre e, e sobre p, aunque vengan después.
    expect(
        invalidRepostReason(_evento(
            6,
            [
              ['e', 'zz'],
              ['q', 'zz'],
            ],
            content: '')),
        contains('tag q'));
    expect(
        invalidRepostReason(_evento(
            6,
            [
              ['p', 'zz'],
              ['e', 'zz'],
            ],
            content: '')),
        contains('tag e'));
    // k acepta lo mismo que int.tryParse: +1 es 1, 0x10 es 16.
    expect(
        invalidRepostReason(_evento(
            6,
            [
              ['e', _hex],
              ['k', '+1'],
            ],
            content: '')),
        isNull);
    expect(
        invalidRepostReason(_evento(
            6,
            [
              ['e', _hex],
              ['k', '0x10'],
            ],
            content: '')),
        contains('k=16'));
    // q coordenada en una nota común pasa; q roto rechaza.
    expect(
        invalidRepostReason(_evento(1, [
          ['q', '30023:$otro:articulo', 'wss://relay.example', otro],
        ])),
        isNull);
    expect(
        invalidRepostReason(_evento(1, [
          ['q', '30023:$otro'],
        ])),
        contains('tag q'));
  });

  test('comentario 1111: una pasada, misma precedencia', () {
    final otro = 'c' * 64;
    List<List<String>> top() => [
          ['E', _hex, 'wss://relay.example', otro],
          ['K', '30023'],
          ['P', otro],
          ['e', _hex, 'wss://relay.example', otro],
          ['k', '30023'],
          ['p', otro],
        ];
    // Bien formados: top-level E/e, coordenada A/a y externo I/i.
    expect(invalidCommentReason(_evento(1111, top())), isNull);
    expect(
        invalidCommentReason(_evento(1111, [
          ['A', '30023:$otro:articulo'],
          ['K', '30023'],
          ['P', otro],
          ['a', '30023:$otro:articulo'],
          ['k', '30023'],
          ['p', otro],
        ])),
        isNull);
    expect(
        invalidCommentReason(_evento(1111, [
          ['I', 'https://example.com/nota'],
          ['K', 'web'],
          ['i', 'https://example.com/nota'],
          ['k', 'web'],
        ])),
        isNull);
    // Contenido en blanco (espacios Unicode incluidos) manda.
    expect(invalidCommentReason(_evento(1111, top(), content: ' \u2003\t')),
        contains('sin contenido'));
    expect(
        invalidCommentReason(_evento(1111, top(), content: '\u200b')), isNull);
    // La raíz se juzga entera antes que el padre, vengan como
    // vengan los tags: P roto gana a un padre sin ámbito.
    expect(
        invalidCommentReason(_evento(1111, [
          ['P', 'zz'],
          ['E', _hex],
          ['K', '30023'],
        ])),
        contains('tag P'));
    // Ámbito duplicado cuenta aunque uno sea válido.
    expect(
        invalidCommentReason(_evento(1111, [
          ['A', '30023:$otro:articulo'],
          ...top(),
        ])),
        contains('exactamente un ámbito raíz'));
    // K numérico sin ceros a la izquierda y hasta 65535.
    for (final k in ['01', '65536', '99999', '+1', '1 ']) {
      final tags = top();
      tags[1] = ['K', k];
      expect(invalidCommentReason(_evento(1111, tags)),
          contains('no es kind numérico'),
          reason: 'K=$k');
    }
    // Coordenada: el autor sale de la coordenada misma.
    expect(
        invalidCommentReason(_evento(1111, [
          ['A', '30023:$_hex:articulo'],
          ['K', '30023'],
          ['P', otro],
          ['a', '30023:$_hex:articulo'],
          ['k', '30023'],
          ['p', otro],
        ])),
        contains('no es el autor de la coordenada'));
  });

  test('contactos kind 3: hex64 y hint ws/wss sin RegExp/Uri', () {
    final otro = 'c' * 64;
    // Lista común: hints con puerto/path, petname, content vacío.
    expect(
        invalidContactsReason(_evento(
            3,
            [
              ['p', _hex, 'wss://relay.example.com', 'amigo'],
              ['p', otro, 'ws://localhost:7777/path?x=1'],
            ],
            content: '')),
        isNull);
    // Content en blanco con espacios Unicode pasa sin copiar.
    expect(
        invalidContactsReason(_evento(
            3,
            [
              ['p', _hex]
            ],
            content: ' \u00a0\ufeff')),
        isNull);
    // Content legacy con bordes NBSP/BOM: trim como antes.
    expect(
        invalidContactsReason(_evento(
            3,
            [
              ['p', _hex]
            ],
            content: '\u00a0{"wss://relay.example.com":{"read":true}}\u00a0')),
        isNull);
    // Pubkey no hex64 y repetida.
    expect(
        invalidContactsReason(_evento(
            3,
            [
              ['p', 'A' * 64]
            ],
            content: '')),
        contains('no es pubkey'));
    expect(
        invalidContactsReason(_evento(
            3,
            [
              ['p', _hex],
              ['p', _hex],
            ],
            content: '')),
        contains('repetida'));
    // Hints que el camino rápido no acepta de una caen a
    // Uri.tryParse: mismo veredicto que antes (host vacío y
    // esquema http rechazan; mayúsculas, puerto >65535 y
    // espacio en el host los acepta tryParse, como antes).
    for (final hint in [
      'wss://',
      'ws://:7777',
      'https://relay.example.com',
    ]) {
      expect(
          invalidContactsReason(_evento(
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
          invalidContactsReason(_evento(
              3,
              [
                ['p', _hex, hint]
              ],
              content: '')),
          isNull,
          reason: hint);
    }
  });

  test('listas NIP-51: ítems sin RegExp y sets en una pasada', () {
    final otro = 'c' * 64;
    // Mute común: p/e hex64, t sin espacios, word en minúsculas.
    expect(
        invalidListReason(_evento(
            10000,
            [
              ['p', _hex],
              ['e', otro],
              ['t', 'tema'],
              ['word', 'spam'],
            ],
            content: '')),
        isNull);
    // p no hex64 (mayúsculas incluidas) y t con espacio/NEL.
    expect(
        invalidListReason(_evento(
            10000,
            [
              ['p', 'A' * 64]
            ],
            content: '')),
        contains('no es hex de 64'));
    for (final t in ['con espacio', '\u0085', '\u00a0']) {
      expect(
          invalidListReason(_evento(
              10000,
              [
                ['t', t]
              ],
              content: '')),
          contains('no es hashtag'),
          reason: t.codeUnits.toString());
    }
    // word: mayúscula ASCII y Unicode rechazan como antes.
    for (final w in ['Spam', 'Ábc', ' ', '\u0085']) {
      expect(
          invalidListReason(_evento(
              10000,
              [
                ['word', w]
              ],
              content: '')),
          contains('minúsculas'),
          reason: w);
    }
    // Coordenada a: formas que int.tryParse aceptaba siguen
    // pasando (+30023), kind >65535 y pubkey rota rechazan.
    expect(
        invalidListReason(_evento(
            10003,
            [
              ['a', '30023:$_hex:articulo'],
              ['a', '+30023:$otro:'],
            ],
            content: '')),
        isNull);
    for (final a in ['65536:$_hex:d', '30023:${'A' * 64}:d', '30023:$_hex']) {
      expect(
          invalidListReason(_evento(
              10003,
              [
                ['a', a]
              ],
              content: '')),
          contains('no es coordenada'),
          reason: a);
    }
    // Set: precedencia d > title duplicado > ítem, como antes.
    expect(
        invalidListReason(_evento(
            30000,
            [
              ['p', 'zz'],
              ['title', 'T'],
              ['title', 'U'],
            ],
            content: '')),
        contains('exactamente un tag d'));
    expect(
        invalidListReason(_evento(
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
        invalidListReason(_evento(
            30000,
            [
              ['d', 'amigos'],
              ['title', 'Amigos'],
              ['p', _hex],
              ['e', otro],
            ],
            content: '')),
        contains('ítem e no va'));
    // Ítems privados en texto plano, con bordes NBSP/BOM.
    expect(
        invalidListReason(_evento(
            10000,
            [
              ['p', _hex]
            ],
            content: '\u00a0[["p","x"]]\ufeff')),
        contains('texto plano'));
    // Emoji set: shortcode escaneado, punto rechaza.
    expect(
        invalidListReason(_evento(
            30030,
            [
              ['d', 'emojis'],
              ['emoji', 'gato_feliz+1', 'https://x.example/g.png'],
            ],
            content: '')),
        isNull);
    expect(
        invalidListReason(_evento(
            30030,
            [
              ['d', 'emojis'],
              ['emoji', 'gato.feliz', 'https://x.example/g.png'],
            ],
            content: '')),
        contains('emoji sin shortcode'));
  });

  test('payload NIP-44 escaneado: canónico pasa, resto no', () {
    String payload(int rawLength, {int version = 2}) {
      final raw = List<int>.filled(rawLength, 0);
      raw[0] = version;
      return base64.encode(raw);
    }

    // Sin pad (99), pad 1 (131) y pad 2 (163): largos de
    // relleno válidos 32, 64 y 96.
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
    // Bits que el pad descarta en no-cero: no canónico.
    for (final rawLength in [131, 163]) {
      final p = payload(rawLength);
      final pad = p.endsWith('==') ? 2 : 1;
      final pos = p.length - pad - 1;
      expect(p[pos], 'A');
      expect(isValidNip44Payload(p.replaceRange(pos, pos + 1, 'B')), isFalse,
          reason: 'trailing bits raw $rawLength');
      // Sin el pad tampoco es canónico.
      expect(isValidNip44Payload(p.substring(0, p.length - pad)), isFalse);
    }
  });

  test('gift wrap 1059: hex64 y hint ws/wss sin RegExp/Uri', () {
    final otro = 'c' * 64;
    String payload(int rawLength) {
      final raw = List<int>.filled(rawLength, 0);
      raw[0] = 2;
      return base64.encode(raw);
    }

    final content = payload(99);
    // Wrap común: un destinatario con hint, otro sin hint.
    expect(
        invalidGiftWrapReason(_evento(
            1059,
            [
              ['p', _hex, 'wss://relay.example.com'],
              ['p', otro],
            ],
            content: content)),
        isNull);
    // Sello 13 sin tags pasa; con tags rechaza.
    expect(invalidGiftWrapReason(_evento(13, [], content: content)), isNull);
    expect(
        invalidGiftWrapReason(_evento(
            13,
            [
              ['p', _hex]
            ],
            content: content)),
        contains('tags'));
    // Pubkey no hex64, repetida y sin p.
    expect(
        invalidGiftWrapReason(_evento(
            1059,
            [
              ['p', 'A' * 64]
            ],
            content: content)),
        contains('hex64'));
    expect(
        invalidGiftWrapReason(_evento(
            1059,
            [
              ['p', _hex],
              ['p', _hex],
            ],
            content: content)),
        contains('repetido'));
    expect(invalidGiftWrapReason(_evento(1059, [], content: content)),
        contains('sin tag p'));
    // Hints fuera de la forma común caen a Uri.tryParse:
    // mismo veredicto que antes (http y host vacío
    // rechazan; mayúsculas y puerto >65535 acepta
    // tryParse, como antes).
    for (final hint in ['https://relay.example.com', 'wss://', '']) {
      expect(
          invalidGiftWrapReason(_evento(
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
          invalidGiftWrapReason(_evento(
              1059,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          isNull,
          reason: hint);
    }
  });

  test('DM kind 4: payload NIP-04 escaneado, hint sin whitespace', () {
    String b64(int n, [int fill = 0]) =>
        base64.encode(List<int>.filled(n, fill));
    final iv = b64(16, 7);
    final content = '${b64(32, 5)}?iv=$iv';
    // Común: p con hint y e con hint.
    expect(
        invalidDirectMessageReason(_evento(
            4,
            [
              ['p', _hex, 'wss://relay.example.com'],
              ['e', 'c' * 64, 'ws://localhost:7777'],
            ],
            content: content)),
        isNull);
    // Mínimo: cifrado de un bloque AES.
    expect(
        invalidDirectMessageReason(_evento(
            4,
            [
              ['p', _hex]
            ],
            content: '${b64(16)}?iv=$iv')),
        isNull);
    // Payloads rotos: sin separador, segundo separador,
    // cifrado no múltiplo de 16, iv de otro largo, sin pad,
    // bits que el pad descarta en no-cero, carácter fuera
    // del alfabeto.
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
          invalidDirectMessageReason(_evento(
              4,
              [
                ['p', _hex]
              ],
              content: bad)),
          contains('payload'),
          reason: bad);
    }
    // Hint con whitespace rechaza (en gift wrap el espacio
    // en el host lo acepta Uri.tryParse; en NIP-04 no).
    for (final hint in [
      'wss://relay example.com',
      'wss://relay.example.com/a b',
      'wss://relay.example.com/a\u00a0b',
      'https://relay.example.com',
    ]) {
      expect(
          invalidDirectMessageReason(_evento(
              4,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          contains('relay hint'),
          reason: hint);
    }
    // Hint fuera de la forma común sin whitespace cae a
    // Uri.tryParse: mismo veredicto que antes.
    for (final hint in [
      'WSS://relay.example.com',
      'wss://relay.example.com:99999',
    ]) {
      expect(
          invalidDirectMessageReason(_evento(
              4,
              [
                ['p', _hex, hint]
              ],
              content: content)),
          isNull,
          reason: hint);
    }
  });

  test('canal 40-44: tags sin listas, hex64 y hint escaneados', () {
    const hint = 'wss://relay.example.com';
    // 42 completo: root + reply + p, todos con hint.
    expect(
        invalidChannelReason(_evento(42, [
          ['e', _hex, hint, 'root'],
          ['e', 'c' * 64, hint, 'reply'],
          ['p', 'd' * 64, hint],
        ])),
        isNull);
    // 41/43/44 bien formados.
    expect(
        invalidChannelReason(_evento(
            41,
            [
              ['e', _hex, hint]
            ],
            content: '{"name":"general"}')),
        isNull);
    expect(
        invalidChannelReason(_evento(
            43,
            [
              ['e', _hex, hint]
            ],
            content: '')),
        isNull);
    expect(
        invalidChannelReason(_evento(
            44,
            [
              ['p', _hex, hint]
            ],
            content: '{"reason":"spam"}')),
        isNull);
    // Precedencia: estructura antes que hex (dos root con
    // id roto sigue siendo error de estructura), hex antes
    // que reply==canal, reply==canal antes que p roto.
    expect(
        invalidChannelReason(_evento(42, [
          ['e', 'zz', hint, 'root'],
          ['e', _hex, hint, 'root'],
        ])),
        contains('root'));
    expect(
        invalidChannelReason(_evento(42, [
          ['e', _hex, hint, 'root'],
          ['e', _hex, hint, 'reply'],
          ['p', 'zz', hint],
        ])),
        contains('no puede ser el canal'));
    // Hex en mayúsculas y hint https rechazan; hint fuera
    // de la forma común cae a Uri.tryParse como antes.
    expect(
        invalidChannelReason(_evento(42, [
          ['e', 'A' * 64, hint, 'root']
        ])),
        contains('hex64'));
    expect(
        invalidChannelReason(_evento(42, [
          ['e', _hex, 'https://relay.example.com', 'root']
        ])),
        contains('relay hint'));
    expect(
        invalidChannelReason(_evento(42, [
          ['e', _hex, 'WSS://relay.example.com', 'root']
        ])),
        isNull);
    // Content solo whitespace (incluido U+00A0/U+2003, del
    // conjunto de trim) rechaza en 42 y pasa como sin
    // reason en 43.
    expect(
        invalidChannelReason(_evento(
            42,
            [
              ['e', _hex, '', 'root']
            ],
            content: '\u00a0\u2003')),
        contains('sin content'));
    expect(
        invalidChannelReason(_evento(
            43,
            [
              ['e', _hex, hint]
            ],
            content: '\u00a0\u2003')),
        isNull);
    // Dos p en 44 y cero e en 43 rechazan.
    expect(
        invalidChannelReason(_evento(44, [
          ['p', _hex, hint],
          ['p', 'c' * 64, hint],
        ])),
        contains('exactamente un tag p'));
    expect(invalidChannelReason(_evento(43, [])),
        contains('exactamente un tag e'));
  });

  test('poll 1068/1018: precedencias y escaneos sin RegExp', () {
    const hint = 'wss://relay.example.com';
    // Encuesta válida completa y mínima.
    expect(
        invalidPollReason(_evento(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b2', 'No'],
          ['relay', hint],
          ['polltype', 'multiplechoice'],
          ['endsAt', '1700000100'],
        ])),
        isNull);
    expect(
        invalidPollReason(_evento(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b', 'No'],
        ])),
        isNull);
    // Precedencia: menos de dos options gana contra una
    // option rota; options gana contra relay roto aunque
    // el relay venga primero; endsAt duplicado gana
    // contra el primer endsAt roto.
    expect(
        invalidPollReason(_evento(1068, [
          ['option', 'a-b', 'Sí'],
        ])),
        contains('al menos dos'));
    expect(
        invalidPollReason(_evento(1068, [
          ['relay', 'https://relay.example.com'],
          ['option', 'a', 'Sí'],
          ['option', 'a', 'Otra'],
        ])),
        contains('repetido'));
    expect(
        invalidPollReason(_evento(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b', 'No'],
          ['endsAt', 'ayer'],
          ['endsAt', '1700000100'],
        ])),
        contains('más de un tag endsAt'));
    // Id de opción con guión/unicode/salto rechaza; relay
    // fuera de la forma común cae a Uri.tryParse como
    // antes (mayúsculas en el esquema pasa, https no).
    expect(
        invalidPollReason(_evento(1068, [
          ['option', 'á', 'Sí'],
          ['option', 'b', 'No'],
        ])),
        contains('alfanumérico'));
    expect(
        invalidPollReason(_evento(1068, [
          ['option', 'a', 'Sí'],
          ['option', 'b', 'No'],
          ['relay', 'WSS://relay.example.com'],
        ])),
        isNull);
    // Pregunta solo whitespace (U+00A0/U+2003, del
    // conjunto de trim) rechaza.
    expect(
        invalidPollReason(_evento(
            1068,
            [
              ['option', 'a', 'Sí'],
              ['option', 'b', 'No'],
            ],
            content: '\u00a0\u2003')),
        contains('sin pregunta'));
    // Respuesta válida con hint, sin hint y con varias
    // response; e duplicado, hex en mayúsculas, hint
    // https y response rota rechazan.
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['e', _hex, hint],
              ['response', 'a'],
            ],
            content: '')),
        isNull);
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['response', 'a'],
              ['response', 'b'],
              ['e', _hex],
            ],
            content: '')),
        isNull);
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['e', _hex],
              ['e', _hex],
              ['response', 'a'],
            ],
            content: '')),
        contains('exactamente un tag e'));
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['e', 'A' * 64],
              ['response', 'a'],
            ],
            content: '')),
        contains('exactamente un tag e'));
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['e', _hex, 'https://relay.example.com'],
              ['response', 'a'],
            ],
            content: '')),
        contains('relay hint'));
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['e', _hex],
              ['response', 'a-b'],
            ],
            content: '')),
        contains('alfanumérico'));
    expect(
        invalidPollReason(_evento(
            1018,
            [
              ['e', _hex],
            ],
            content: '')),
        contains('sin tag response'));
  });

  test('insignias NIP-58: tags sin listas, urls e ids escaneados', () {
    final coord = '30009:$_hex:gold';
    // Definición completa bien formada.
    expect(
        invalidBadgeReason(_evento(30009, [
          ['d', 'gold'],
          ['name', 'Gold'],
          ['description', 'Brilla'],
          ['image', 'https://example.com/badge.png', '1024x1024'],
          ['thumb', 'https://example.com/thumb.png', '256x256'],
        ])),
        isNull);
    // Image gana contra thumb aunque el thumb venga antes.
    expect(
        invalidBadgeReason(_evento(30009, [
          ['thumb', 'mal'],
          ['image', 'https://example.com/i.png'],
          ['d', 'gold'],
        ])),
        contains('tag thumb'));
    expect(
        invalidBadgeReason(_evento(30009, [
          ['thumb', 'https://example.com/t.png', '0x10'],
          ['image', 'mal'],
          ['d', 'gold'],
        ])),
        contains('tag image'));
    // Duplicado de image gana contra la URL rota.
    expect(
        invalidBadgeReason(_evento(30009, [
          ['d', 'gold'],
          ['image', 'mal'],
          ['image', 'https://example.com/i.png'],
        ])),
        contains('image duplicado'));
    // Name en blanco (incluido whitespace Unicode) y duplicado.
    expect(
        invalidBadgeReason(_evento(30009, [
          ['d', 'gold'],
          ['name', '\u00a0'],
        ])),
        contains('name vacío'));
    expect(
        invalidBadgeReason(_evento(30009, [
          ['d', 'gold'],
          ['description', ''],
          ['name', 'x'],
          ['name', 'y'],
        ])),
        contains('name duplicado'));
    // Dimensiones con cero inicial no pasan; sin dimensiones sí.
    expect(
        invalidBadgeReason(_evento(30009, [
          ['d', 'gold'],
          ['image', 'https://example.com/i.png', '01x10'],
        ])),
        contains('dimensiones'));
    expect(
        invalidBadgeReason(_evento(30009, [
          ['d', 'gold'],
          ['image', 'https://example.com/i.png', ''],
        ])),
        isNull);
    // Premio: emisor propio, p con hint; otro emisor no.
    expect(
        invalidBadgeReason(_evento(8, [
          ['a', coord, 'wss://relay.example.com'],
          ['p', 'b' * 64, 'wss://relay.example.com'],
        ])),
        isNull);
    expect(
        invalidBadgeReason(_evento(8, [
          ['a', '30009:${'b' * 64}:gold'],
          ['p', 'b' * 64],
        ])),
        contains('solo lo firma el emisor'));
    expect(
        invalidBadgeReason(_evento(8, [
          ['a', coord],
          ['p', 'b' * 64, 'https://relay.example.com'],
        ])),
        contains('relay hint del tag p'));
    expect(
        invalidBadgeReason(_evento(8, [
          ['a', coord],
          ['p', 'B' * 64],
        ])),
        contains('no es pubkey hex64'));
    // Perfil: pares a+e, set entero solo en 10008, huérfanos no.
    expect(
        invalidBadgeReason(_evento(10008, [
          ['a', coord, 'wss://relay.example.com'],
          ['e', 'b' * 64, 'wss://relay.example.com'],
          ['a', '30008:$_hex:set1'],
        ])),
        isNull);
    expect(
        invalidBadgeReason(_evento(30008, [
          ['a', '30008:$_hex:set1'],
        ])),
        contains('no es coordenada 30009'));
    expect(
        invalidBadgeReason(_evento(10008, [
          ['a', coord],
          ['a', '30008:$_hex:set1'],
        ])),
        contains('sin su e de premio'));
    expect(
        invalidBadgeReason(_evento(10008, [
          ['e', 'b' * 64],
        ])),
        contains('sin su a de definición'));
    expect(
        invalidBadgeReason(_evento(10008, [
          ['a', coord],
          ['e', 'b' * 64],
          ['a', '30009:$_hex:silver'],
          ['e', 'b' * 64],
        ])),
        contains('premio e repetido'));
  });

  test('borradores NIP-37: tags sin listas, k y coordenada escaneados', () {
    final payload = 'Ag${'A' * 130}'; // NIP-44 v2 mínimo válido
    // 31234: d único + k requerido; content vacío = borrado.
    expect(
        invalidDraftReason(_evento(
            31234,
            [
              ['d', 'borrador-1'],
              ['k', '1'],
            ],
            content: '')),
        isNull);
    expect(
        invalidDraftReason(_evento(
            31234,
            [
              ['d', 'borrador-1'],
              ['k', '1'],
            ],
            content: payload)),
        isNull);
    expect(
        invalidDraftReason(_evento(
            31234,
            [
              ['k', '1'],
            ],
            content: '')),
        contains('exactamente un tag d'));
    expect(
        invalidDraftReason(_evento(
            31234,
            [
              ['d', 'x'],
              ['d', 'y'],
              ['k', '1'],
            ],
            content: '')),
        contains('exactamente un tag d'));
    expect(
        invalidDraftReason(_evento(
            31234,
            [
              ['d', 'x'],
            ],
            content: '')),
        contains('sin tag k'));
    // k: canónico 0..65535, nunca 31234, sin repetir.
    for (final bad in ['01', '31234', '65536', '-1', ' 1', '']) {
      expect(
          invalidDraftReason(_evento(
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
        invalidDraftReason(_evento(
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
        invalidDraftReason(_evento(
            31234,
            [
              ['d', 'x'],
              ['k', '0'],
              ['k', '65535'],
            ],
            content: 'texto plano')),
        contains('sin payload NIP-44'));
    // 1234: a al 31234 propio, hint ws(s) opcional, k opcional.
    expect(
        invalidDraftReason(_evento(
            1234,
            [
              ['a', '31234:$_hex:borrador-1', 'wss://relay.example.com'],
              ['k', '1'],
            ],
            content: payload)),
        isNull);
    expect(
        invalidDraftReason(_evento(
            1234,
            [
              ['a', '31234:${'b' * 64}:borrador-1'],
            ],
            content: payload)),
        contains('borrador ajeno'));
    expect(
        invalidDraftReason(_evento(
            1234,
            [
              ['a', '31234:$_hex:'],
            ],
            content: payload)),
        contains('debe ser "31234:<pubkey>:<d>"'));
    // Coordenada cortísima: motivo de rechazo, no excepción.
    expect(
        invalidDraftReason(_evento(
            1234,
            [
              ['a', 'x'],
            ],
            content: payload)),
        contains('debe ser "31234:<pubkey>:<d>"'));
    expect(
        invalidDraftReason(_evento(
            1234,
            [
              ['a', '31234:$_hex:d1', 'https://relay.example.com'],
            ],
            content: payload)),
        contains('hint de relay'));
    // 10013: solo -, nonce, expiration públicos.
    expect(
        invalidDraftReason(_evento(
            10013,
            [
              ['nonce', 'abc'],
              ['expiration', '1799999999'],
            ],
            content: payload)),
        isNull);
    expect(
        invalidDraftReason(_evento(
            10013,
            [
              ['relay', 'wss://relay.example.com'],
            ],
            content: payload)),
        contains('sin tags públicos'));
  });

  test('calendario NIP-52: una pasada, fechas/tzid/geohash escaneados', () {
    final hex2 = 'b' * 64;
    // 31923 completo bien formado.
    expect(
        invalidCalendarReason(_evento(31923, [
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
    // 31922: fecha real, bisiesto y end exclusivo.
    expect(
        invalidCalendarReason(_evento(31922, [
          ['d', 'ev1'],
          ['name', 'Viejo'],
          ['start', '2024-02-29'],
          ['end', '2024-03-01'],
        ])),
        isNull);
    for (final bad in ['2023-02-29', '1900-02-29', '2026-13-01', '2026-1-1']) {
      expect(
          invalidCalendarReason(_evento(31922, [
            ['d', 'ev1'],
            ['title', 'T'],
            ['start', bad],
          ])),
          contains('fecha ISO'),
          reason: 'start="$bad"');
    }
    // Precedencia: d antes que title, image antes que g,
    // location antes que t/r/p/a, a antes que start/D.
    expect(
        invalidCalendarReason(_evento(31922, [
          ['title', ' '],
        ])),
        contains('exactamente un tag d'));
    expect(
        invalidCalendarReason(_evento(31922, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['g', 'aio'],
          ['image', 'ftp://example.com/i.png'],
          ['start', '2026-12-20'],
        ])),
        contains('tag image'));
    expect(
        invalidCalendarReason(_evento(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['t', 'con espacio'],
          ['location', ''],
          ['start', '1700000000'],
          ['D', '19675'],
        ])),
        contains('tag location'));
    expect(
        invalidCalendarReason(_evento(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['a', '31922:$hex2:ev'],
          ['start', 'no-es-unix'],
        ])),
        contains('tag a de kind 31923'));
    // tzid, unix y D.
    expect(
        invalidCalendarReason(_evento(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['start', '1700000000'],
          ['start_tzid', 'America//Montevideo'],
          ['D', '19675'],
        ])),
        contains('identificador IANA'));
    expect(
        invalidCalendarReason(_evento(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['start', '1700000000'],
          ['end', '1700086400'],
          ['D', '19676'],
        ])),
        contains('no cubre el día de start'));
    expect(
        invalidCalendarReason(_evento(31923, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['start', '1700000000'],
          ['D', '19675'],
          ['D', '19675'],
        ])),
        contains('tag D repetido'));
    // Coordenada con kind en formas que int.tryParse acepta.
    expect(
        invalidCalendarReason(_evento(31922, [
          ['d', 'ev1'],
          ['title', 'T'],
          ['a', '+31924:$hex2:cal'],
          ['start', '2026-12-20'],
        ])),
        isNull);
    // 31924 colección y 31925 RSVP.
    expect(
        invalidCalendarReason(_evento(31924, [
          ['d', 'cal1'],
          ['title', 'Mi calendario'],
          ['a', '31922:$hex2:ev1', 'wss://relay.example.com'],
          ['a', '31923:$hex2:ev2'],
        ])),
        isNull);
    expect(
        invalidCalendarReason(_evento(31924, [
          ['d', 'cal1'],
          ['title', 'Mi calendario'],
          ['a', '31924:$hex2:otra'],
        ])),
        contains('coordenada 31922/31923'));
    expect(
        invalidCalendarReason(_evento(31925, [
          ['d', 'rsvp1'],
          ['status', 'accepted'],
          ['fb', 'busy'],
          ['a', '31922:$hex2:ev1', 'wss://relay.example.com'],
          ['e', _hex, 'wss://relay.example.com'],
          ['p', hex2, 'wss://relay.example.com'],
        ])),
        isNull);
    expect(
        invalidCalendarReason(_evento(31925, [
          ['d', 'rsvp1'],
          ['status', 'accepted'],
          ['a', '31922:$hex2:ev1'],
          ['p', _hex],
        ])),
        contains('autor del evento'));
  });

  test('wallet NIP-47 escaneado: tokens, hints y payload igual', () {
    final hex2 = 'b' * 64;
    final hex3 = '0123456789abcdef' * 4;
    String nip04(int bytes) => '${base64.encode(List<int>.filled(bytes, 7))}'
        '?iv=${base64.encode(List<int>.filled(16, 3))}';
    // Info completo válido; repetidos antes que forma, y
    // espaciado antes que repetidos (precedencia original).
    expect(
        invalidWalletReason(_evento(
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
            _evento(13194, const [], content: 'pay_invoice  pay_invoice')),
        contains('separados por un espacio'));
    expect(invalidWalletReason(_evento(13194, const [], content: 'Bad Bad')),
        contains('tokens repetidos'));
    expect(
        invalidWalletReason(_evento(
            13194,
            [
              ['encryption', 'nip44']
            ],
            content: 'pay_invoice')),
        contains('esquema de cifrado desconocido'));
    expect(
        invalidWalletReason(_evento(
            13194,
            [
              ['extensions', '2']
            ],
            content: 'pay_invoice')),
        contains('token inválido: 2'));
    // Más de 32 tokens: repetido al final igual se caza.
    final many = [for (var i = 0; i < 40; i++) 'tok$i'].join(' ');
    expect(
        invalidWalletReason(_evento(13194, const [], content: many)), isNull);
    expect(invalidWalletReason(_evento(13194, const [], content: '$many tok0')),
        contains('tokens repetidos'));
    // Pedido NIP-04 con hint válido; hint con espacio en el
    // path sigue rechazado (la prohibición de whitespace es
    // propia de NIP-47, no del escáner compartido).
    expect(
        invalidWalletReason(_evento(
            23194,
            [
              ['p', hex2, 'wss://relay.example.com'],
              ['encryption', 'nip04'],
            ],
            content: nip04(128))),
        isNull);
    expect(
        invalidWalletReason(_evento(
            23194,
            [
              ['p', hex2, 'wss://relay.example.com/a b'],
            ],
            content: nip04(128))),
        contains('relay hint de p'));
    // Respuesta sin esquema: NIP-04 canónico pasa, con bits
    // de relleno no canónicos no.
    expect(
        invalidWalletReason(_evento(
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
        invalidWalletReason(_evento(
            23195,
            [
              ['p', hex2],
              ['e', hex3],
            ],
            content: nonCanonical)),
        contains('sin payload nip04 válido'));
  });

  test('remote signing NIP-46: hint escaneado, whitespace igual', () {
    final hex2 = 'b' * 64;
    final raw = List<int>.filled(99, 0);
    raw[0] = 2;
    final payload = base64.encode(raw);
    // Hint común y con puerto/path pasan; mayúsculas y host
    // entre corchetes caen al camino Uri de siempre.
    for (final hint in [
      'wss://relay.example.com',
      'ws://relay.example.com:7777/nostr',
      'WSS://Relay.Example.COM/Path',
      'wss://[::1]:7777',
      // Puerto >65535: Uri.tryParse lo aceptaba y sigue
      // aceptado por el fallback, igual que antes.
      'wss://relay.example.com:65536',
    ]) {
      expect(
          invalidRemoteSigningReason(_evento(
              24133,
              [
                ['p', hex2, hint]
              ],
              content: payload)),
          isNull,
          reason: hint);
    }
    // Whitespace en cualquier parte sigue rechazado (la
    // prohibición es propia de este validador, no del
    // escáner compartido), igual que esquema no ws(s).
    for (final hint in [
      'wss://relay.example.com/a b',
      'wss://relay.example.com/a\tb',
      'wss://relay.example.com/\u00a0',
      ' https://relay.example.com',
      'https://relay.example.com',
      'wss://',
    ]) {
      expect(
          invalidRemoteSigningReason(_evento(
              24133,
              [
                ['p', hex2, hint]
              ],
              content: payload)),
          contains('relay hint de p'),
          reason: hint);
    }
    // Sin hint, con tags de ruteo, pasa; p al propio autor y
    // tag ajeno siguen rechazados con el mismo motivo.
    expect(
        invalidRemoteSigningReason(_evento(
            24133,
            [
              ['expiration', '1899999999'],
              ['p', hex2],
            ],
            content: payload)),
        isNull);
    expect(
        invalidRemoteSigningReason(_evento(
            24133,
            [
              ['p', _hex]
            ],
            content: payload)),
        contains('propio autor'));
    expect(
        invalidRemoteSigningReason(_evento(
            24133,
            [
              ['t', 'x'],
              ['p', hex2],
            ],
            content: payload)),
        contains('solo va el'));
  });
}
