/// NIP-29 groups test over WebSocket: create-group 9007 private/
/// restricted/closed, metadata 39000-39003 signed by the relay,
/// non-member neither writes nor reads, closed join rejected, single-use
/// 9009 invitation, kind 9 chat live only to members,
/// moderator only deletes (9005), edit-metadata 9002, unknown
/// previous rejected, pins 9010→39005, leave 9022, fake
/// metadata rejected and delete-group 9008 purging. NIP-11 declares 29.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-29: managed group with membership and roles', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // admin
    final beto = NostrKeys.generate(); // member by invitation
    final carla = NostrKeys.generate(); // moderator
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var dt = 0;
    Event ev(NostrKeys who, int kind, String content,
            List<List<String>> tags) =>
        Event.create(who,
            kind: kind,
            content: content,
            tags: tags,
            createdAt: now + (dt++));
    const group = 'mate-club';
    List<List<String>> h([List<List<String>> extra = const []]) => [
          ['h', group],
          ...extra,
        ];

    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCarla = await rt.connect();
    await authenticate(cAna, ana);
    await authenticate(cBeto, beto);

    final createGroup = ev(
        ana,
        9007,
        '',
        h([
          ['name', 'Mate Club'],
          ['about', 'grupo de prueba'],
          ['private'],
          ['restricted'],
          ['closed'],
          ['supported_kinds', '9', '1'],
        ]));
    final okCreate = await publish(cAna, createGroup);
    print('create-group: $okCreate');
    expect(okCreate[2], isTrue);

    // Metadata signed by the relay (self), not by Ana.
    var r = await reqUntilEose(await rt.connect(), 'meta', {
      'kinds': [39000, 39001, 39002, 39003],
      'authors': [rt.identity.publicKey],
      '#d': [group],
    });
    final byKind = {for (final e in r.events) e['kind'] as int: e};
    print('metadata kinds: ${byKind.keys.toList()..sort()}');
    expect(byKind.keys.toSet(), {39000, 39001, 39002, 39003});
    expect(byKind[39000]!['tags'], contains(equals(['name', 'Mate Club'])));
    expect(byKind[39000]!['tags'], contains(equals(['private'])));
    expect(byKind[39001]!['tags'],
        contains(equals(['p', ana.publicKey, 'admin'])));
    expect(byKind[39002]!['tags'], contains(equals(['p', ana.publicKey])));
    expect(byKind[39003]!['tags'].toString(), contains('moderator'));

    // Non-member: does not write (restricted) and closed join without code no.
    final chatForeign = ev(beto, 9, 'hola sin ser miembro', h());
    var ok = await publish(cBeto, chatForeign);
    print('non-member chat: $ok');
    expect(ok[2], isFalse);
    expect(ok[3], contains('restricted:'));
    ok = await publish(cBeto, ev(beto, 9021, 'quiero entrar', h()));
    print('closed join without code: $ok');
    expect(ok[2], isFalse);
    expect(ok[3], contains('cerrado'));

    // Single-use invitation; the code is not served by REQ.
    ok = await publish(
        cAna,
        ev(
            ana,
            9009,
            '',
            h([
              ['code', 'secreto-123']
            ])));
    expect(ok[2], isTrue);
    r = await reqUntilEose(await rt.connect(), 'invites', {
      'kinds': [9009],
      '#h': [group],
    });
    expect(r.events, isEmpty, reason: 'the code is not stored in clear');

    ok = await publish(
        cBeto,
        ev(
            beto,
            9021,
            '',
            h([
              ['code', 'secreto-123']
            ])));
    print('join with invitation: $ok');
    expect(ok[2], isTrue);
    ok = await publish(
        cCarla,
        ev(
            carla,
            9021,
            '',
            h([
              ['code', 'secreto-123']
            ])));
    expect(ok[2], isFalse, reason: 'invitation already used');

    // Ana listens to the group live (authenticated, member).
    cAna.send([
      'REQ',
      'grupo-vivo',
      {
        'kinds': [9],
        '#h': [group]
      }
    ]);
    expect((await cAna.next())[0], 'EOSE');
    // Anonymous Carla subscribes but the private stuff reaches her neither in
    // history: EOSE without events.
    final cAnon = await rt.connect();
    cAnon.send([
      'REQ',
      'grupo-anon',
      {
        'kinds': [9, 9000, 9002],
        '#h': [group]
      }
    ]);
    // There are hidden private events: AUTH + EOSE with auth hint
    // (NIP-67), but no group EVENT.
    expect((await cAnon.next())[0], 'AUTH');
    final eoseAnon = await cAnon.next();
    expect(eoseAnon[0], 'EOSE');
    expect(eoseAnon[2], contains('auth'));

    final chatBeto = ev(beto, 9, 'hola grupo, soy beto', h());
    expect((await publish(cBeto, chatBeto))[2], isTrue);
    final live = await cAna.next();
    print('live group: ${live[2]['content']}');
    expect(live[2]['id'], chatBeto.id);

    // Unknown previous and unsupported kind: rejected.
    ok = await publish(
        cBeto,
        ev(
            beto,
            9,
            'con previous falso',
            h([
              ['previous', 'deadbeef']
            ])));
    expect(ok[2], isFalse);
    expect(ok[3], contains('previous'));
    ok = await publish(
        cBeto,
        ev(
            beto,
            7,
            '+',
            h([
              ['e', chatBeto.id]
            ])));
    expect(ok[2], isFalse);
    expect(ok[3], contains('supported_kinds'));

    // Carla enters as moderator by admin put-user; cannot
    // edit metadata, can delete Beto message.
    ok = await publish(
        cAna,
        ev(
            ana,
            9000,
            '',
            h([
              ['p', carla.publicKey, 'moderator']
            ])));
    expect(ok[2], isTrue);
    ok = await publish(
        cCarla,
        ev(
            carla,
            9002,
            '',
            h([
              ['name', 'Hackeado']
            ])));
    print('edit-metadata moderator: $ok');
    expect(ok[2], isFalse);
    ok = await publish(
        cCarla,
        ev(
            carla,
            9005,
            'spam',
            h([
              ['e', chatBeto.id]
            ])));
    print('delete-event moderator: $ok');
    expect(ok[2], isTrue);
    r = await reqUntilEose(cBeto, 'tras-borrado', {
      'kinds': [9],
      '#h': [group],
    });
    expect(r.events, isEmpty, reason: 'group message deleted');

    // Admin edits metadata (full state) and sets a pin.
    final noteAna = ev(ana, 1, 'nota fijada del grupo', h());
    expect((await publish(cAna, noteAna))[2], isTrue);
    ok = await publish(
        cAna,
        ev(
            ana,
            9002,
            '',
            h([
              ['name', 'Mate Club 2'],
              ['about', 'grupo de prueba'],
              ['private'],
              ['restricted'],
              ['closed'],
              ['supported_kinds', '9', '1'],
            ])));
    expect(ok[2], isTrue);
    ok = await publish(
        cAna,
        ev(
            ana,
            9010,
            '',
            h([
              ['e', noteAna.id]
            ])));
    expect(ok[2], isTrue);
    r = await reqUntilEose(await rt.connect(), 'meta2', {
      'kinds': [39000, 39005],
      '#d': [group],
    });
    final meta2 = {for (final e in r.events) e['kind'] as int: e};
    expect(meta2[39000]!['tags'], contains(equals(['name', 'Mate Club 2'])));
    expect(meta2[39005]!['tags'], contains(equals(['e', noteAna.id])));

    // Fake metadata signed by a user: rejected.
    ok = await publish(
        cBeto,
        ev(beto, 39000, '', [
          ['d', group],
          ['name', 'Falso'],
        ]));
    expect(ok[2], isFalse);
    expect(ok[3], contains('solo lo firma el relay'));

    // Beto leaves: stops being a member and no longer writes.
    ok = await publish(cBeto, ev(beto, 9022, 'me voy', h()));
    print('leave: $ok');
    expect(ok[2], isTrue);
    ok = await publish(cBeto, ev(beto, 9, 'sigo acá?', h()));
    expect(ok[2], isFalse);
    r = await reqUntilEose(await rt.connect(), 'miembros', {
      'kinds': [39002],
      '#d': [group],
    });
    final members = [
      for (final t in r.events.single['tags'] as List)
        if ((t as List)[0] == 'p') t[1]
    ];
    print('final members: $members');
    expect(members, containsAll([ana.publicKey, carla.publicKey]));
    expect(members, isNot(contains(beto.publicKey)));

    // Delete-group purges history and metadata.
    cAna.send(['CLOSE', 'grupo-vivo']);
    ok = await publish(cAna, ev(ana, 9008, '', h()));
    print('delete-group: $ok');
    expect(ok[2], isTrue);
    r = await reqUntilEose(await rt.connect(), 'tras-delete', {
      '#h': [group],
    });
    expect(r.events, isEmpty);
    r = await reqUntilEose(await rt.connect(), 'meta-borrada', {
      'kinds': [39000, 39001, 39002, 39003, 39005],
      '#d': [group],
    });
    expect(r.events, isEmpty);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(29));
  });
}
