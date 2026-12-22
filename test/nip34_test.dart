// NIP-34 test over WebSocket: repo announcement 30617 (web/
// clone/relays/maintainers/r euc/t) and state 30618 (refs/
// HEAD) live, edit replacing by author+`d`, root patch
// 1617 with commit/committer, PR 1618 + update
// 1619, issue 1621 with free label, NIP-22 comment
// 1111 on the issue, statuses 1631 applied (q/merge-commit/
// applied-as-commits) and 1632 closed, grasp list 10317 that
// replaces; `#a`/`#d`/`#r`/`#e` filters. Rejections without
// storing for each kind. NIP-11 declares 34 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

void main() {
  test('NIP-34: git (repo, patch, PR, issue, statuses)', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // maintainer
    final beto = NostrKeys.generate(); // contributor
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    const euc = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const tip = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const tip2 = 'cccccccccccccccccccccccccccccccccccccccc';
    const merge = 'dddddddddddddddddddddddddddddddddddddddd';
    final coord = '30617:${ana.publicKey}:ndart';

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [
          30617,
          30618,
          1617,
          1618,
          1619,
          1621,
          1630,
          1631,
          1632,
          10317,
        ],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    Future<void> liveReceived(Event e, WsClient c) async {
      expect((await publish(c, e))[2], isTrue, reason: 'kind ${e.kind}');
      final m = await cReader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], e.id, reason: 'kind ${e.kind} live');
    }

    // Complete announcement from the spec example.
    final repo = Event.create(
      ana,
      kind: 30617,
      content: '',
      tags: [
        ['d', 'ndart'],
        ['name', 'ndart'],
        ['description', 'Relay Nostr en Dart'],
        ['web', 'https://example.com/ndart'],
        ['clone', 'https://example.com/ndart.git', 'git@example.com:ndart.git'],
        ['relays', 'wss://relay.example.com'],
        ['r', euc, 'euc'],
        ['maintainers', beto.publicKey],
        ['t', 'nostr'],
      ],
      createdAt: now,
    );
    await liveReceived(repo, cAna);

    // Repo state: refs + HEAD.
    final stateRepo = Event.create(
      ana,
      kind: 30618,
      content: '',
      tags: [
        ['d', 'ndart'],
        ['refs/heads/main', tip],
        ['refs/tags/v0.1', euc],
        ['HEAD', 'ref: refs/heads/main'],
      ],
      createdAt: now + 1,
    );
    await liveReceived(stateRepo, cAna);

    // Root patch with commit/committer/empty pgp.
    final patch = Event.create(
      beto,
      kind: 1617,
      content:
          'From abc Mon Sep 17 00:00:00 2001\n'
          'Subject: [PATCH] arreglo\n\n---\n',
      tags: [
        ['a', coord],
        ['r', euc],
        ['r', tip],
        ['p', ana.publicKey],
        ['t', 'root'],
        ['commit', tip],
        ['parent-commit', euc],
        ['commit-pgp-sig', ''],
        ['committer', 'Beto', 'beto@example.com', '$now', '-180'],
      ],
      createdAt: now + 2,
    );
    await liveReceived(patch, cBeto);

    // PR + tip update.
    final pr = Event.create(
      beto,
      kind: 1618,
      content: 'Propongo esto',
      tags: [
        ['a', coord],
        ['r', euc],
        ['p', ana.publicKey],
        ['subject', 'Mejora del relay'],
        ['t', 'enhancement'],
        ['c', tip],
        ['clone', 'https://example.com/beto/ndart.git'],
        ['branch-name', 'mejora'],
        ['merge-base', euc],
      ],
      createdAt: now + 3,
    );
    await liveReceived(pr, cBeto);

    final prUpdate = Event.create(
      beto,
      kind: 1619,
      content: '',
      tags: [
        ['a', coord],
        ['r', euc],
        ['p', ana.publicKey],
        ['E', pr.id],
        ['P', beto.publicKey],
        ['c', tip2],
        ['clone', 'https://example.com/beto/ndart.git'],
        ['merge-base', euc],
      ],
      createdAt: now + 4,
    );
    await liveReceived(prUpdate, cBeto);

    // Issue with free label (uppercase: not a NIP-24 hashtag).
    final issue = Event.create(
      beto,
      kind: 1621,
      content: 'Falla al conectar',
      tags: [
        ['a', coord],
        ['p', ana.publicKey],
        ['subject', 'Falla de conexión'],
        ['t', 'Bug'],
      ],
      createdAt: now + 5,
    );
    await liveReceived(issue, cBeto);

    // Reply to the issue: NIP-22 kind 1111 comment.
    final comment = Event.create(
      ana,
      kind: 1111,
      content: 'Lo reviso',
      tags: [
        ['E', issue.id],
        ['K', '1621'],
        ['P', beto.publicKey],
        ['e', issue.id],
        ['k', '1621'],
        ['p', beto.publicKey],
      ],
      createdAt: now + 6,
    );
    expect((await publish(cAna, comment))[2], isTrue);

    // Applied status of the patch and closed of the issue.
    final applied = Event.create(
      ana,
      kind: 1631,
      content: 'Aplicado, gracias',
      tags: [
        ['e', patch.id, '', 'root'],
        ['p', ana.publicKey],
        ['p', beto.publicKey],
        ['a', coord],
        ['r', euc],
        ['q', patch.id, 'wss://relay.example.com', beto.publicKey],
        ['merge-commit', merge],
        ['r', merge],
        ['applied-as-commits', merge],
      ],
      createdAt: now + 7,
    );
    await liveReceived(applied, cAna);

    final closed = Event.create(
      ana,
      kind: 1632,
      content: '',
      tags: [
        ['e', issue.id, '', 'root'],
        ['p', ana.publicKey],
        ['p', beto.publicKey],
        ['a', coord],
      ],
      createdAt: now + 8,
    );
    await liveReceived(closed, cAna);

    // Beto grasp list.
    final grasp = Event.create(
      beto,
      kind: 10317,
      content: '',
      tags: [
        ['g', 'wss://grasp.example.com'],
      ],
      createdAt: now + 9,
    );
    await liveReceived(grasp, cBeto);
    cReader.send(['CLOSE', 'vivo']);
    print(
      'live: repo, state, patch, PR+update, issue, '
      '1631, 1632, grasp',
    );

    // Filters: by repo coordinate, by d, by commit r
    // and by state root e.
    var r = await reqUntilEose(cReader, 'q1', {
      '#a': [coord],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      patch.id,
      pr.id,
      prUpdate.id,
      issue.id,
      applied.id,
      closed.id,
    });
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [30617, 30618],
      '#d': ['ndart'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {repo.id, stateRepo.id});
    r = await reqUntilEose(cReader, 'q3', {
      '#r': [euc],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      repo.id,
      patch.id,
      pr.id,
      prUpdate.id,
      applied.id,
    });
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [1631, 1632],
      '#e': [patch.id],
    });
    expect(r.events.map((e) => e['id']), [applied.id]);
    print('REQ #a: 6, #d: 2, #r euc: 5, #e root: applied');

    // Announcement edit replaces by author+d; new state
    // replaces the previous one; empty grasp removes the list.
    final repo2 = Event.create(
      ana,
      kind: 30617,
      content: '',
      tags: [
        ['d', 'ndart'],
        ['name', 'ndart'],
        ['description', 'Relay Nostr en Dart + SQLite'],
        ['r', euc, 'euc'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cAna, repo2))[2], isTrue);
    final state2 = Event.create(
      ana,
      kind: 30618,
      content: '',
      tags: [
        ['d', 'ndart'],
        ['refs/heads/main', tip2],
        ['HEAD', 'ref: refs/heads/main'],
      ],
      createdAt: now + 21,
    );
    expect((await publish(cAna, state2))[2], isTrue);
    final grasp2 = Event.create(
      beto,
      kind: 10317,
      content: '',
      tags: [],
      createdAt: now + 22,
    );
    expect((await publish(cBeto, grasp2))[2], isTrue);

    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [30617, 30618, 10317],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      repo2.id,
      state2.id,
      grasp2.id,
    });
    print('30617/30618 replacement by d and empty 10317: only the new ones');

    // Invalid shape: neither gets in nor is stored.
    final invalid = <(String, int, String, List<List<String>>)>[
      (
        'repo sin d',
        30617,
        '',
        [
          ['name', 'x'],
        ],
      ),
      (
        'repo con content',
        30617,
        'hola',
        [
          ['d', 'x'],
        ],
      ),
      (
        'repo clone no git',
        30617,
        '',
        [
          ['d', 'x'],
          ['clone', 'no es url'],
        ],
      ),
      (
        'repo relays http',
        30617,
        '',
        [
          ['d', 'x'],
          ['relays', 'https://r.example.com'],
        ],
      ),
      (
        'repo maintainer roto',
        30617,
        '',
        [
          ['d', 'x'],
          ['maintainers', 'zz'],
        ],
      ),
      (
        'repo r sin euc',
        30617,
        '',
        [
          ['d', 'x'],
          ['r', euc],
        ],
      ),
      (
        'estado ref remota',
        30618,
        '',
        [
          ['d', 'x'],
          ['refs/remotes/o/main', tip],
        ],
      ),
      (
        'estado ref sin commit',
        30618,
        '',
        [
          ['d', 'x'],
          ['refs/heads/main', 'zz'],
        ],
      ),
      (
        'estado HEAD roto',
        30618,
        '',
        [
          ['d', 'x'],
          ['HEAD', 'main'],
        ],
      ),
      (
        'patch sin a',
        1617,
        'patch',
        [
          ['p', ana.publicKey],
        ],
      ),
      (
        'patch a de otro kind',
        1617,
        'patch',
        [
          ['a', '30023:${ana.publicKey}:x'],
          ['p', ana.publicKey],
        ],
      ),
      (
        'patch sin content',
        1617,
        '',
        [
          ['a', coord],
          ['p', ana.publicKey],
        ],
      ),
      (
        'patch root y root-revision',
        1617,
        'patch',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['t', 'root'],
          ['t', 'root-revision'],
        ],
      ),
      (
        'patch committer roto',
        1617,
        'patch',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['committer', 'Beto', 'b@e.com', 'ayer', '-180'],
        ],
      ),
      (
        'PR sin c',
        1618,
        'pr',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['clone', 'https://e.com/x.git'],
        ],
      ),
      (
        'PR sin clone',
        1618,
        'pr',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['c', tip],
        ],
      ),
      (
        'PR branch con espacios',
        1618,
        'pr',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['c', tip],
          ['clone', 'https://e.com/x.git'],
          ['branch-name', 'mi rama'],
        ],
      ),
      (
        'update sin E',
        1619,
        '',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['P', beto.publicKey],
          ['c', tip],
          ['clone', 'https://e.com/x.git'],
        ],
      ),
      (
        'update K distinto',
        1619,
        '',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['E', pr.id],
          ['P', beto.publicKey],
          ['K', '1621'],
          ['c', tip],
          ['clone', 'https://e.com/x.git'],
        ],
      ),
      (
        'issue sin p',
        1621,
        'issue',
        [
          ['a', coord],
        ],
      ),
      (
        'issue etiqueta repetida',
        1621,
        'issue',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['t', 'Bug'],
          ['t', 'Bug'],
        ],
      ),
      (
        'estado sin root',
        1630,
        '',
        [
          ['e', issue.id],
          ['p', ana.publicKey],
        ],
      ),
      (
        'estado q en cerrado',
        1632,
        '',
        [
          ['e', issue.id, '', 'root'],
          ['p', ana.publicKey],
          ['q', patch.id],
        ],
      ),
      (
        'aplicado merge roto',
        1631,
        '',
        [
          ['e', patch.id, '', 'root'],
          ['p', ana.publicKey],
          ['merge-commit', 'zz'],
        ],
      ),
      (
        'grasp http',
        10317,
        '',
        [
          ['g', 'https://grasp.example.com'],
        ],
      ),
      (
        'grasp con content',
        10317,
        'hola',
        [
          ['g', 'wss://grasp.example.com'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(
        beto,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 30 + i,
      );
      final ok = await publish(cBeto, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-34'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [30617, 30618, 1617, 1618, 1619, 1621, 1630, 1631, 1632, 10317],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      repo2.id,
      state2.id,
      patch.id,
      pr.id,
      prUpdate.id,
      issue.id,
      applied.id,
      closed.id,
      grasp2.id,
    });
    print('only the 9 current valid ones stored');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(34));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
