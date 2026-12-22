// NIP-CD test over WebSocket: the service publishes the
// 31992 definition from the spec example (`/ban` with required
// pubkey arg + optional text, kind/tag/relay
// scopes), edits it and replaces by `d` (the old one does not clobber,
// another `d` coexists); a user installs the command in her
// 10992 list and invokes it in a kind 9 chat with qualifier
// `@nostr:npub…`, live and by REQ `#a`/`#h`. The executor
// library parses the invocation against the definition and
// checks the scope; text that does not parse still gets in
// as a common note. Rejections without storing or clobbering the
// valid definition: without `d`, `command` with `/`/blank/`@`,
// without title/description, unknown-typed arg, enum without
// options, non-enum with options, required after optional,
// two non-text optionals, text not last, repeated arg
// name, `kind:`/`author:`/`relay:`/unknown/repeated
// scope and installed 10992 to another kind, with non-ws(s)
// hint or repeated. NIP-11 declares CD in extensions
// (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/slash_command.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-CD: definition 31992, installed 10992, invocation', () async {
    final rt = await start();
    addTearDown(rt.close);
    final service = NostrKeys.generate();
    final user = NostrKeys.generate();
    final annoying = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cService = await rt.connect();
    final cUser = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [31992, 9],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    List<List<String>> tagsBan(String title) => [
      ['d', '8f2c1a'],
      ['command', 'ban'],
      ['title', title],
      ['description', 'Removes a user. Reply to a message to ban its author.'],
      ['arg', 'target', 'pubkey', 'required', 'Who to ban'],
      ['arg', 'reason', 'text', 'optional', 'Why'],
      ['s', 'kind:9'],
      ['s', 'kind:11'],
      ['s', 'tag:h:62af9b0'],
      ['s', 'relay:wss://relay.example'],
    ];
    final def = Event.create(
      service,
      kind: 31992,
      content: '',
      tags: tagsBan('Ban a user'),
      createdAt: now,
    );
    expect((await publish(cService, def))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], def.id);

    // Edit: same author+kind+d replaces; the old one does not clobber.
    final def2 = Event.create(
      service,
      kind: 31992,
      content: '',
      tags: tagsBan('Ban a user (v2)'),
      createdAt: now + 10,
    );
    expect((await publish(cService, def2))[2], isTrue);
    expect((await cReader.next())[2]['id'], def2.id);
    final defOld = Event.create(
      service,
      kind: 31992,
      content: '',
      tags: tagsBan('Viejo'),
      createdAt: now + 5,
    );
    expect((await publish(cService, defOld))[2], isTrue);

    // Another `d` from the same service coexists: /poll with enum,
    // bool and number to exercise the typed parser.
    final defPoll = Event.create(
      service,
      kind: 31992,
      content: '',
      tags: [
        ['d', 'poll1'],
        ['command', 'poll'],
        ['title', 'Encuesta'],
        ['description', 'Crea una encuesta.'],
        ['arg', 'tema', 'word', 'required', 'Tema'],
        ['arg', 'modo', 'enum', 'required', 'Modo', 'abierta', 'cerrada'],
        ['arg', 'dias', 'number', 'optional', 'Días'],
      ],
      createdAt: now + 11,
    );
    expect((await publish(cService, defPoll))[2], isTrue);
    expect((await cReader.next())[2]['id'], defPoll.id);

    // Installed: 10992 list with `a` to the definition.
    final coord = '31992:${service.publicKey}:8f2c1a';
    final installed = Event.create(
      user,
      kind: 10992,
      content: '',
      tags: [
        ['a', coord, 'wss://relay.example'],
        ['a', '31992:${service.publicKey}:poll1'],
      ],
      createdAt: now + 12,
    );
    expect((await publish(cUser, installed))[2], isTrue);

    // Invocation: plain text in kind 9 of the scope group,
    // with qualifier and pubkey arg in nostr:npub form.
    final invocation = Event.create(
      user,
      kind: 9,
      content:
          '/ban@nostr:${encodeNpub(service.publicKey)} '
          'nostr:${encodeNpub(annoying.publicKey)} '
          'repeatedly spamming links',
      tags: [
        ['h', '62af9b0'],
      ],
      createdAt: now + 13,
    );
    expect((await publish(cUser, invocation))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], invocation.id);
    cReader.send(['CLOSE', 'vivo']);

    // Text that does not parse still gets in, as a common note.
    for (final (i, text) in [
      ' /ban no empieza en 0',
      '/banana no es /ban',
      '/ban sin argumentos',
    ].indexed) {
      final note = Event.create(
        user,
        kind: 1,
        content: text,
        tags: [],
        createdAt: now + 14 + i,
      );
      expect((await publish(cUser, note))[2], isTrue, reason: text);
    }

    var request = await reqUntilEose(cReader, 'defs', {
      'kinds': [31992],
      'authors': [service.publicKey],
    });
    expect(request.events.map((e) => e['id']).toSet(), {def2.id, defPoll.id});
    request = await reqUntilEose(cReader, 'inst', {
      'kinds': [10992],
      '#a': [coord],
    });
    expect(request.events.map((e) => e['id']), [installed.id]);
    request = await reqUntilEose(cReader, 'inv', {
      'kinds': [9],
      '#h': ['62af9b0'],
    });
    expect(request.events.map((e) => e['id']), [invocation.id]);
    print('CD: definition replaces, installed and invocation OK');

    // Executor library: parsing + scope against def2.
    final definition = SlashDefinition.fromEvent(def2);
    expect(definition.command, 'ban');
    expect(
      slashScopeIncludes(
        definition,
        invocation,
        relayUrl: 'wss://relay.example',
      ),
      isTrue,
    );
    // Without knowing the relay, the relay: scope does not include.
    expect(slashScopeIncludes(definition, invocation), isFalse);
    // Out-of-scope kind and distinct group stay out.
    final noteKind1 = Event.create(
      user,
      kind: 1,
      content: invocation.content,
      tags: [
        ['h', '62af9b0'],
      ],
      createdAt: now + 20,
    );
    expect(
      slashScopeIncludes(
        definition,
        noteKind1,
        relayUrl: 'wss://relay.example',
      ),
      isFalse,
    );
    final otherGroup = Event.create(
      user,
      kind: 9,
      content: invocation.content,
      tags: [
        ['h', 'otro'],
      ],
      createdAt: now + 21,
    );
    expect(
      slashScopeIncludes(
        definition,
        otherGroup,
        relayUrl: 'wss://relay.example',
      ),
      isFalse,
    );

    final values = slashInvocation(definition, invocation);
    expect(values?['target'], 'nostr:${encodeNpub(annoying.publicKey)}');
    expect(values?['reason'], 'repeatedly spamming links');
    // Bare qualifier and hex target also parse; without
    // reason (optional) too.
    final bare = Event.create(
      user,
      kind: 9,
      content:
          '/ban@${encodeNpub(service.publicKey)} '
          '${annoying.publicKey}',
      tags: [
        ['h', '62af9b0'],
      ],
      createdAt: now + 22,
    );
    expect(slashInvocation(definition, bare), {'target': annoying.publicKey});
    // Qualifier to another executor, missing the required and
    // /banana are not an invocation of this definition.
    final foreign = Event.create(
      user,
      kind: 9,
      content:
          '/ban@nostr:${encodeNpub(annoying.publicKey)} '
          '${annoying.publicKey} x',
      tags: [],
      createdAt: now + 23,
    );
    expect(slashInvocation(definition, foreign), isNull);
    final withoutTarget = Event.create(
      user,
      kind: 9,
      content: '/ban',
      tags: [],
      createdAt: now + 24,
    );
    expect(slashInvocation(definition, withoutTarget), isNull);
    final banana = Event.create(
      user,
      kind: 9,
      content: '/banana ${annoying.publicKey}',
      tags: [],
      createdAt: now + 25,
    );
    expect(slashInvocation(definition, banana), isNull);

    // /poll: enum outside options and extra token do not parse.
    final defPollP = SlashDefinition.fromEvent(defPoll);
    Event invPoll(String content, int t) =>
        Event.create(user, kind: 9, content: content, tags: [], createdAt: t);
    expect(
      slashInvocation(defPollP, invPoll('/poll mate abierta 3', now + 26)),
      {'tema': 'mate', 'modo': 'abierta', 'dias': '3'},
    );
    expect(
      slashInvocation(defPollP, invPoll('/poll mate secreta', now + 27)),
      isNull,
    );
    expect(
      slashInvocation(
        defPollP,
        invPoll('/poll mate abierta 3 extra', now + 28),
      ),
      isNull,
    );
    print('CD: invocation parser and scope OK');

    // Rejections: neither stored nor clobbering the valid definition.
    List<List<String>> withoutTag(String name) =>
        tagsBan('Ban a user').where((t) => t[0] != name).toList();
    final invalid = <(String, NostrKeys, int, List<List<String>>)>[
      ('31992 without d', service, 31992, withoutTag('d')),
      (
        '31992 command con /',
        service,
        31992,
        [
          for (final t in tagsBan('X'))
            t[0] == 'command' ? ['command', '/ban'] : t,
        ],
      ),
      (
        '31992 command con @',
        service,
        31992,
        [
          for (final t in tagsBan('X'))
            t[0] == 'command' ? ['command', 'ban@x'] : t,
        ],
      ),
      ('31992 without title', service, 31992, withoutTag('title')),
      ('31992 without description', service, 31992, withoutTag('description')),
      (
        '31992 arg tipo desconocido',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'x', 'magia', 'required', 'X'],
        ],
      ),
      (
        '31992 enum sin opciones',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'modo', 'enum', 'required', 'Modo'],
        ],
      ),
      (
        '31992 no-enum con opciones',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'tema', 'word', 'required', 'Tema', 'mate'],
        ],
      ),
      (
        '31992 required tras optional',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'a', 'word', 'optional', 'A'],
          ['arg', 'b', 'word', 'required', 'B'],
        ],
      ),
      (
        '31992 dos opcionales no-texto',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'a', 'word', 'optional', 'A'],
          ['arg', 'b', 'number', 'optional', 'B'],
        ],
      ),
      (
        '31992 text no último',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'texto', 'text', 'optional', 'Texto'],
          ['arg', 'b', 'word', 'optional', 'B'],
        ],
      ),
      (
        '31992 arg nombre repetido',
        service,
        31992,
        [
          ...withoutTag('arg'),
          ['arg', 'a', 'word', 'required', 'A'],
          ['arg', 'a', 'number', 'required', 'Otra'],
        ],
      ),
      (
        '31992 alcance kind roto',
        service,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'kind:abc'],
        ],
      ),
      (
        '31992 alcance author no hex64',
        service,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'author:xyz'],
        ],
      ),
      (
        '31992 alcance relay no ws',
        service,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'relay:https://relay.example'],
        ],
      ),
      (
        '31992 alcance desconocido',
        service,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'grupo:62af9b0'],
        ],
      ),
      (
        '31992 alcance repetido',
        service,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'kind:9'],
        ],
      ),
      (
        '10992 a a otro kind',
        user,
        10992,
        [
          ['a', '30023:${service.publicKey}:articulo'],
        ],
      ),
      (
        '10992 hint no ws',
        user,
        10992,
        [
          ['a', coord, 'https://relay.example'],
        ],
      ),
      (
        '10992 instalado repetido',
        user,
        10992,
        [
          ['a', coord],
          ['a', coord, 'wss://relay.example'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, keys, kind, tags) = invalid[i];
      final ev = Event.create(
        keys,
        kind: kind,
        content: '',
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cService, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-CD'), reason: name);
    }
    print('CD: ${invalid.length} rejections without storing');

    request = await reqUntilEose(cReader, 'defs2', {
      'kinds': [31992],
      'authors': [service.publicKey],
    });
    expect(request.events.map((e) => e['id']).toSet(), {def2.id, defPoll.id});
    request = await reqUntilEose(cReader, 'inst2', {
      'kinds': [10992],
      'authors': [user.publicKey],
    });
    expect(request.events.map((e) => e['id']), [installed.id]);

    final info = await rt.info11();
    print(
      'supported_nip_extensions: '
      '${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('CD'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
