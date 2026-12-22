// NIP-72 test over WebSocket: community 34550 (complete spec
// definition, replacement by author+`d`), first-level
// 1111 post with root `A`/`K=34550`, moderator and anyone
// 4550 approval (the spec leaves to the client
// deciding which approvals it honors), `a`-only approval
// of an addressable without embedded, `e`+`a` with
// embedded and cross-post to two communities; `#a`/
// `#e` filters. Rejections without storing: definition without `d`/duplicate,
// malformed or repeated `name`/`image`/moderator `p`/`relay`,
// and approval without community `a`, without post,
// malformed or non-matching `e`/`p`/`k`, embedded
// absent with `e`, non-JSON, from another id/author, with bad
// signature or protected. NIP-11 declares 72 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-72: moderated communities 34550/4550', () async {
    final rt = await start();
    addTearDown(rt.close);
    final owner = NostrKeys.generate();
    final mod = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cOwner = await rt.connect();
    final cMod = await rt.connect();
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();
    final coord = '34550:${owner.publicKey}:dart';
    final coord2 = '34550:${beto.publicKey}:rust';

    List<List<String>> definition({String name = 'Dart en español'}) => [
      ['d', 'dart'],
      ['name', name],
      ['description', 'Comunidad de Dart y Nostr'],
      ['image', 'https://ejemplo.org/dart.png', '256x256'],
      ['rules', 'Sin spam'],
      ['p', owner.publicKey, 'wss://relay.ejemplo.org', 'moderator'],
      ['p', mod.publicKey, '', 'moderator'],
      ['relay', 'wss://relay.ejemplo.org', 'requests'],
      ['relay', 'wss://relay.ejemplo.org', 'approvals'],
      ['relay', 'wss://otro.ejemplo.org'],
    ];

    // Definition live and stored.
    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [34550],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');
    final def1 = Event.create(
      owner,
      kind: 34550,
      content: '',
      tags: definition(),
      createdAt: now,
    );
    expect((await publish(cOwner, def1))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], def1.id);
    cReader.send(['CLOSE', 'vivo']);

    // Replacement by author+d: only the new version remains.
    final def2 = Event.create(
      owner,
      kind: 34550,
      content: '',
      tags: definition(name: 'Dart y Nostr'),
      createdAt: now + 10,
    );
    expect((await publish(cOwner, def2))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q-def', {
      'kinds': [34550],
      '#d': ['dart'],
    });
    expect(r.events.map((e) => e['id']), [def2.id]);

    // Second community (for cross-post).
    final defBeto = Event.create(
      beto,
      kind: 34550,
      content: '',
      tags: [
        ['d', 'rust'],
        ['name', 'Rust'],
        ['p', beto.publicKey, '', 'moderator'],
      ],
      createdAt: now,
    );
    expect((await publish(cBeto, defBeto))[2], isTrue);

    // First-level NIP-22 post scoped to the community.
    final post = Event.create(
      ana,
      kind: 1111,
      content: '¡Hola!',
      tags: [
        ['A', coord, 'wss://relay.ejemplo.org'],
        ['a', coord, 'wss://relay.ejemplo.org'],
        ['P', owner.publicKey],
        ['p', owner.publicKey],
        ['K', '34550'],
        ['k', '34550'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cAna, post))[2], isTrue);

    // Moderator approval, with the post embedded.
    final approval = Event.create(
      mod,
      kind: 4550,
      content: jsonEncode(post.toJson()),
      tags: [
        ['a', coord, 'wss://relay.ejemplo.org'],
        ['e', post.id, 'wss://relay.ejemplo.org'],
        ['p', ana.publicKey],
        ['k', '1111'],
      ],
      createdAt: now + 21,
    );
    expect((await publish(cMod, approval))[2], isTrue);

    // Anyone can approve; the client decides whether to honor.
    final approvalBeto = Event.create(
      beto,
      kind: 4550,
      content: jsonEncode(post.toJson()),
      tags: [
        ['a', coord],
        ['a', coord2],
        ['e', post.id],
        ['p', ana.publicKey],
        ['k', '1111'],
      ],
      createdAt: now + 22,
    );
    expect((await publish(cBeto, approvalBeto))[2], isTrue);

    // a-only approval of an addressable: without embedded
    // authorizes future changes; e+a embeds the version.
    final article = Event.create(
      ana,
      kind: 30023,
      content: 'Texto',
      tags: [
        ['d', 'guia'],
        ['title', 'Guía'],
      ],
      createdAt: now + 23,
    );
    expect((await publish(cAna, article))[2], isTrue);
    final coordArt = '30023:${ana.publicKey}:guia';
    final approvalA = Event.create(
      mod,
      kind: 4550,
      content: '',
      tags: [
        ['a', coord],
        ['a', coordArt],
        ['p', ana.publicKey],
        ['k', '30023'],
      ],
      createdAt: now + 24,
    );
    expect((await publish(cMod, approvalA))[2], isTrue);
    final approvalEA = Event.create(
      mod,
      kind: 4550,
      content: jsonEncode(article.toJson()),
      tags: [
        ['a', coord],
        ['a', coordArt],
        ['e', article.id],
        ['p', ana.publicKey],
        ['k', '30023'],
      ],
      createdAt: now + 25,
    );
    expect((await publish(cMod, approvalEA))[2], isTrue);

    // Filters: community and post approvals.
    r = await reqUntilEose(cReader, 'q-apr', {
      'kinds': [4550],
      '#a': [coord],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      approval.id,
      approvalBeto.id,
      approvalA.id,
      approvalEA.id,
    });
    r = await reqUntilEose(cReader, 'q-e', {
      'kinds': [4550],
      '#e': [post.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      approval.id,
      approvalBeto.id,
    });

    // Rejections: none of this is stored.
    final protected = Event.create(
      ana,
      kind: 1,
      content: 'secreto',
      tags: [
        ['-'],
      ],
      createdAt: now + 30,
    );
    final signatureBad = {...post.toJson(), 'sig': '0' * 128};
    List<List<String>> aprTags({
      List<List<String>>? extra,
      bool withoutCommunity = false,
    }) => [
      if (!withoutCommunity) ['a', coord],
      ['e', post.id],
      ['p', ana.publicKey],
      ['k', '1111'],
      ...?extra,
    ];
    final invalid = <(String, Event)>[
      (
        'definición sin d',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['name', 'Sin d'],
          ],
          createdAt: now + 40,
        ),
      ),
      (
        'definición d duplicado',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'dart'],
            ['d', 'otra'],
          ],
          createdAt: now + 41,
        ),
      ),
      (
        'name duplicado',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x1'],
            ['name', 'Uno'],
            ['name', 'Dos'],
          ],
          createdAt: now + 42,
        ),
      ),
      (
        'image no URL',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x2'],
            ['image', 'dart.png'],
          ],
          createdAt: now + 43,
        ),
      ),
      (
        'image dimensiones malas',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x3'],
            ['image', 'https://ejemplo.org/d.png', '256'],
          ],
          createdAt: now + 44,
        ),
      ),
      (
        'moderador no hex',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x4'],
            ['p', 'no-hex', '', 'moderator'],
          ],
          createdAt: now + 45,
        ),
      ),
      (
        'moderador marca admin',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x5'],
            ['p', mod.publicKey, '', 'admin'],
          ],
          createdAt: now + 46,
        ),
      ),
      (
        'moderador repetido',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x6'],
            ['p', mod.publicKey, '', 'moderator'],
            ['p', mod.publicKey, '', 'moderator'],
          ],
          createdAt: now + 47,
        ),
      ),
      (
        'relay http',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x7'],
            ['relay', 'https://relay.ejemplo.org', 'requests'],
          ],
          createdAt: now + 48,
        ),
      ),
      (
        'relay marca mala',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x8'],
            ['relay', 'wss://relay.ejemplo.org', 'chat'],
          ],
          createdAt: now + 49,
        ),
      ),
      (
        'relay repetido',
        Event.create(
          owner,
          kind: 34550,
          content: '',
          tags: [
            ['d', 'x9'],
            ['relay', 'wss://relay.ejemplo.org', 'requests'],
            ['relay', 'wss://relay.ejemplo.org', 'requests'],
          ],
          createdAt: now + 50,
        ),
      ),
      (
        'aprobación sin comunidad',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: aprTags(withoutCommunity: true),
          createdAt: now + 51,
        ),
      ),
      (
        'comunidad sin d en coordenada',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: [
            ['a', '34550:${owner.publicKey}:'],
            ['e', post.id],
            ['p', ana.publicKey],
          ],
          createdAt: now + 52,
        ),
      ),
      (
        'comunidad repetida',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: aprTags(
            extra: [
              ['a', coord],
            ],
          ),
          createdAt: now + 53,
        ),
      ),
      (
        'sin e ni a de post',
        Event.create(
          mod,
          kind: 4550,
          content: '',
          tags: [
            ['a', coord],
            ['p', ana.publicKey],
          ],
          createdAt: now + 54,
        ),
      ),
      (
        'e no hex',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: [
            ['a', coord],
            ['e', 'xyz'],
            ['p', ana.publicKey],
          ],
          createdAt: now + 55,
        ),
      ),
      (
        'dos e',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: aprTags(
            extra: [
              ['e', article.id],
            ],
          ),
          createdAt: now + 56,
        ),
      ),
      (
        'sin p autor',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: [
            ['a', coord],
            ['e', post.id],
          ],
          createdAt: now + 57,
        ),
      ),
      (
        'p no hex',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: [
            ['a', coord],
            ['e', post.id],
            ['p', 'ana'],
          ],
          createdAt: now + 58,
        ),
      ),
      (
        'k no numérico',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: [
            ['a', coord],
            ['e', post.id],
            ['p', ana.publicKey],
            ['k', 'nota'],
          ],
          createdAt: now + 59,
        ),
      ),
      (
        'k no coincide con a de post',
        Event.create(
          mod,
          kind: 4550,
          content: '',
          tags: [
            ['a', coord],
            ['a', coordArt],
            ['p', ana.publicKey],
            ['k', '1111'],
          ],
          createdAt: now + 60,
        ),
      ),
      (
        'content vacío con e',
        Event.create(
          mod,
          kind: 4550,
          content: '',
          tags: aprTags(),
          createdAt: now + 61,
        ),
      ),
      (
        'content no JSON',
        Event.create(
          mod,
          kind: 4550,
          content: 'aprobado!',
          tags: aprTags(),
          createdAt: now + 62,
        ),
      ),
      (
        'embebido de otro id',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(article.toJson()),
          tags: aprTags(),
          createdAt: now + 63,
        ),
      ),
      (
        'embebido de otro autor que p',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(post.toJson()),
          tags: [
            ['a', coord],
            ['e', post.id],
            ['p', beto.publicKey],
            ['k', '1111'],
          ],
          createdAt: now + 64,
        ),
      ),
      (
        'embebido con firma mala',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(signatureBad),
          tags: aprTags(),
          createdAt: now + 65,
        ),
      ),
      (
        'embebido protegido',
        Event.create(
          mod,
          kind: 4550,
          content: jsonEncode(protected.toJson()),
          tags: [
            ['a', coord],
            ['e', protected.id],
            ['p', ana.publicKey],
            ['k', '1'],
          ],
          createdAt: now + 66,
        ),
      ),
      (
        'a de post direccionable sin d',
        Event.create(
          mod,
          kind: 4550,
          content: '',
          tags: [
            ['a', coord],
            ['a', '30023:${ana.publicKey}:'],
            ['p', ana.publicKey],
          ],
          createdAt: now + 67,
        ),
      ),
    ];
    for (final (name, ev) in invalid) {
      final ok = await publish(cMod, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-72'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // Only the valid ones remained.
    r = await reqUntilEose(cReader, 'q-todo', {
      'kinds': [34550, 4550],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      def2.id,
      defBeto.id,
      approval.id,
      approvalBeto.id,
      approvalA.id,
      approvalEA.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(72));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
