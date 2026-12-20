/// NIP-05 test over WebSocket: DNS identifier `nip05` in
/// kind 0 live (normal, root `_@domain`, subdomain with
/// hyphens/dots/underscore in the local-part, uppercase
/// domain —DNS is case-insensitive— and empty `nip05` that
/// removes the identifier), 31990 card with valid and
/// invalid nip05, and rejections without storing or clobbering the valid profile
/// (without `@`, double `@`, local-part with uppercase/space/`+`,
/// leading/trailing/double dot, domain without dot, empty
/// label or hyphen at the edge, underscore in domain,
/// port, path, IP, one-letter TLD, non-string nip05).
/// Verifying `.well-known/nostr.json` is the client's job; the
/// relay only validates shape. NIP-11 declares 5 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-05: DNS identifier in kind 0 metadata', () async {
    final rt = await start();
    addTearDown(rt.close);
    final author = NostrKeys.generate();
    final root = NostrKeys.generate();
    final other = NostrKeys.generate();
    final reader = await rt.connect();
    final cAuthor = await rt.connect();
    final cRoot = await rt.connect();
    final cOther = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [0]
      }
    ]);
    expect((await reader.next())[0], 'EOSE');

    Event profile(NostrKeys who, Object? nip05, int created) =>
        Event.create(who,
            kind: 0,
            content: jsonEncode({'name': 'Ana', 'nip05': nip05}),
            createdAt: created);

    final valid = profile(author, 'ana@example.com', now);
    expect((await publish(cAuthor, valid))[2], isTrue);
    var m = await reader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], valid.id);
    expect(jsonDecode(m[2]['content'] as String)['nip05'], 'ana@example.com');

    // Root: _@domain is shown as the domain alone.
    final fromRoot = profile(root, '_@example.com', now);
    expect((await publish(cRoot, fromRoot))[2], isTrue);
    expect((await reader.next())[2]['id'], fromRoot.id);

    // Local-part with . _ - and digits, subdomain with hyphen,
    // uppercase domain: gets in as is, without normalizing.
    final complete =
        profile(other, 'ana.maria_2-x@Nostr.Example-Domain.com', now);
    expect((await publish(cOther, complete))[2], isTrue);
    expect((await reader.next())[2]['id'], complete.id);
    reader.send(['CLOSE', 'vivo']);

    // 31990 card: metadata-type content requires the same shape.
    final cardOk = Event.create(other,
        kind: 31990,
        content: jsonEncode({'name': 'App', 'nip05': 'app@example.com'}),
        tags: [
          ['d', 'app1'],
          ['k', '1'],
        ],
        createdAt: now + 1);
    expect((await publish(cOther, cardOk))[2], isTrue);
    final cardBad = Event.create(other,
        kind: 31990,
        content: jsonEncode({'name': 'App', 'nip05': 'App@example.com'}),
        tags: [
          ['d', 'app2'],
          ['k', '1'],
        ],
        createdAt: now + 2);
    final okCard = await publish(cOther, cardBad);
    expect(okCard[2], isFalse);
    expect(okCard[3], contains('NIP-05'));

    final invalid = <(String, Object?)>[
      ('without at sign', 'ana.example.com'),
      ('doble arroba', 'ana@x@example.com'),
      ('empty local', '@example.com'),
      ('empty domain', 'ana@'),
      ('local with uppercase', 'Ana@example.com'),
      ('local with space', 'ana maria@example.com'),
      ('local with plus', 'ana+nostr@example.com'),
      ('punto inicial', '.ana@example.com'),
      ('punto final', 'ana.@example.com'),
      ('punto doble', 'ana..maria@example.com'),
      ('domain without dot', 'ana@localhost'),
      ('empty label', 'ana@example..com'),
      ('hyphen at the edge', 'ana@-example.com'),
      ('underscore in domain', 'ana@exa_mple.com'),
      ('with port', 'ana@example.com:8443'),
      ('with path', 'ana@example.com/nostr'),
      ('IP', 'ana@192.168.0.1'),
      ('TLD one letter', 'ana@example.c'),
      ('nip05 not a string', 42),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, nip05) = invalid[i];
      // Newer than the valid one: if it got in, it would clobber it.
      final ev = profile(author, nip05, now + 10 + i);
      final ok = await publish(cAuthor, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-05'), reason: name);
    }

    // The valid profile is still the one served.
    var r = await reqUntilEose(reader, 'perfil', {
      'kinds': [0],
      'authors': [author.publicKey],
    });
    expect(r.events.map((e) => e['id']), [valid.id]);

    // Empty nip05 removes the identifier and replaces.
    final withdrawn = profile(author, '', now + 100);
    expect((await publish(cAuthor, withdrawn))[2], isTrue);
    r = await reqUntilEose(reader, 'perfil2', {
      'kinds': [0],
      'authors': [author.publicKey],
    });
    expect(r.events.map((e) => e['id']), [withdrawn.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(5));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
