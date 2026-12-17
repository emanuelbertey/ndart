/// Test NIP-34 por WebSocket: anuncio de repo 30617 (web/
/// clone/relays/maintainers/r euc/t) y estado 30618 (refs/
/// HEAD) en vivo, edición que reemplaza por autor+`d`, patch
/// 1617 root con commit/committer, PR 1618 + actualización
/// 1619, issue 1621 con etiqueta libre, comentario NIP-22
/// 1111 sobre el issue, estados 1631 aplicado (q/merge-commit/
/// applied-as-commits) y 1632 cerrado, lista grasp 10317 que
/// reemplaza; filtros `#a`/`#d`/`#r`/`#e`. Rechazos sin
/// guardar por cada kind. NIP-11 declara 34 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

void main() {
  test('NIP-34: git (repo, patch, PR, issue, estados)', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate(); // mantenedora
    final beto = NostrKeys.generate(); // contribuidor
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    const euc = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const tip = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const tip2 = 'cccccccccccccccccccccccccccccccccccccccc';
    const merge = 'dddddddddddddddddddddddddddddddddddddddd';
    final coord = '30617:${ana.publicKey}:ndart';

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [30617, 30618, 1617, 1618, 1619, 1621, 1630, 1631, 1632, 10317]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    Future<void> enVivo(Event e, ClienteWs c) async {
      expect((await publicar(c, e))[2], isTrue, reason: 'kind ${e.kind}');
      final m = await cLector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], e.id, reason: 'kind ${e.kind} en vivo');
    }

    // Anuncio completo del ejemplo de la spec.
    final repo = Event.create(ana,
        kind: 30617,
        content: '',
        tags: [
          ['d', 'ndart'],
          ['name', 'ndart'],
          ['description', 'Relay Nostr en Dart'],
          ['web', 'https://example.com/ndart'],
          [
            'clone',
            'https://example.com/ndart.git',
            'git@example.com:ndart.git'
          ],
          ['relays', 'wss://relay.example.com'],
          ['r', euc, 'euc'],
          ['maintainers', beto.publicKey],
          ['t', 'nostr'],
        ],
        createdAt: ahora);
    await enVivo(repo, cAna);

    // Estado del repo: refs + HEAD.
    final estadoRepo = Event.create(ana,
        kind: 30618,
        content: '',
        tags: [
          ['d', 'ndart'],
          ['refs/heads/main', tip],
          ['refs/tags/v0.1', euc],
          ['HEAD', 'ref: refs/heads/main'],
        ],
        createdAt: ahora + 1);
    await enVivo(estadoRepo, cAna);

    // Patch root con commit/committer/pgp vacío.
    final patch = Event.create(beto,
        kind: 1617,
        content: 'From abc Mon Sep 17 00:00:00 2001\n'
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
          ['committer', 'Beto', 'beto@example.com', '$ahora', '-180'],
        ],
        createdAt: ahora + 2);
    await enVivo(patch, cBeto);

    // PR + actualización del tip.
    final pr = Event.create(beto,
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
        createdAt: ahora + 3);
    await enVivo(pr, cBeto);

    final prUpdate = Event.create(beto,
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
        createdAt: ahora + 4);
    await enVivo(prUpdate, cBeto);

    // Issue con etiqueta libre (mayúscula: no es hashtag NIP-24).
    final issue = Event.create(beto,
        kind: 1621,
        content: 'Falla al conectar',
        tags: [
          ['a', coord],
          ['p', ana.publicKey],
          ['subject', 'Falla de conexión'],
          ['t', 'Bug'],
        ],
        createdAt: ahora + 5);
    await enVivo(issue, cBeto);

    // Respuesta al issue: comentario NIP-22 kind 1111.
    final comentario = Event.create(ana,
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
        createdAt: ahora + 6);
    expect((await publicar(cAna, comentario))[2], isTrue);

    // Estado aplicado del patch y cerrado del issue.
    final aplicado = Event.create(ana,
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
        createdAt: ahora + 7);
    await enVivo(aplicado, cAna);

    final cerrado = Event.create(ana,
        kind: 1632,
        content: '',
        tags: [
          ['e', issue.id, '', 'root'],
          ['p', ana.publicKey],
          ['p', beto.publicKey],
          ['a', coord],
        ],
        createdAt: ahora + 8);
    await enVivo(cerrado, cAna);

    // Lista grasp de beto.
    final grasp = Event.create(beto,
        kind: 10317,
        content: '',
        tags: [
          ['g', 'wss://grasp.example.com'],
        ],
        createdAt: ahora + 9);
    await enVivo(grasp, cBeto);
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: repo, estado, patch, PR+update, issue, '
        '1631, 1632, grasp');

    // Filtros: por coordenada del repo, por d, por commit r
    // y por e root del estado.
    var r = await pedir(cLector, 'q1', {
      '#a': [coord]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {patch.id, pr.id, prUpdate.id, issue.id, aplicado.id, cerrado.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [30617, 30618],
      '#d': ['ndart']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {repo.id, estadoRepo.id});
    r = await pedir(cLector, 'q3', {
      '#r': [euc]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {repo.id, patch.id, pr.id, prUpdate.id, aplicado.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [1631, 1632],
      '#e': [patch.id]
    });
    expect(r.eventos.map((e) => e['id']), [aplicado.id]);
    print('REQ #a: 6, #d: 2, #r euc: 5, #e root: aplicado');

    // Edición del anuncio reemplaza por autor+d; estado nuevo
    // reemplaza al anterior; grasp vacío retira la lista.
    final repo2 = Event.create(ana,
        kind: 30617,
        content: '',
        tags: [
          ['d', 'ndart'],
          ['name', 'ndart'],
          ['description', 'Relay Nostr en Dart + SQLite'],
          ['r', euc, 'euc'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, repo2))[2], isTrue);
    final estado2 = Event.create(ana,
        kind: 30618,
        content: '',
        tags: [
          ['d', 'ndart'],
          ['refs/heads/main', tip2],
          ['HEAD', 'ref: refs/heads/main'],
        ],
        createdAt: ahora + 21);
    expect((await publicar(cAna, estado2))[2], isTrue);
    final grasp2 = Event.create(beto,
        kind: 10317, content: '', tags: [], createdAt: ahora + 22);
    expect((await publicar(cBeto, grasp2))[2], isTrue);

    r = await pedir(cLector, 'q5', {
      'kinds': [30617, 30618, 10317]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {repo2.id, estado2.id, grasp2.id});
    print('reemplazo 30617/30618 por d y 10317 vacío: solo los nuevos');

    // Forma inválida: no entra ni se guarda.
    final invalidos = <(String, int, String, List<List<String>>)>[
      (
        'repo sin d',
        30617,
        '',
        [
          ['name', 'x']
        ]
      ),
      (
        'repo con content',
        30617,
        'hola',
        [
          ['d', 'x']
        ]
      ),
      (
        'repo clone no git',
        30617,
        '',
        [
          ['d', 'x'],
          ['clone', 'no es url']
        ]
      ),
      (
        'repo relays http',
        30617,
        '',
        [
          ['d', 'x'],
          ['relays', 'https://r.example.com']
        ]
      ),
      (
        'repo maintainer roto',
        30617,
        '',
        [
          ['d', 'x'],
          ['maintainers', 'zz']
        ]
      ),
      (
        'repo r sin euc',
        30617,
        '',
        [
          ['d', 'x'],
          ['r', euc]
        ]
      ),
      (
        'estado ref remota',
        30618,
        '',
        [
          ['d', 'x'],
          ['refs/remotes/o/main', tip]
        ]
      ),
      (
        'estado ref sin commit',
        30618,
        '',
        [
          ['d', 'x'],
          ['refs/heads/main', 'zz']
        ]
      ),
      (
        'estado HEAD roto',
        30618,
        '',
        [
          ['d', 'x'],
          ['HEAD', 'main']
        ]
      ),
      (
        'patch sin a',
        1617,
        'patch',
        [
          ['p', ana.publicKey]
        ]
      ),
      (
        'patch a de otro kind',
        1617,
        'patch',
        [
          ['a', '30023:${ana.publicKey}:x'],
          ['p', ana.publicKey]
        ]
      ),
      (
        'patch sin content',
        1617,
        '',
        [
          ['a', coord],
          ['p', ana.publicKey]
        ]
      ),
      (
        'patch root y root-revision',
        1617,
        'patch',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['t', 'root'],
          ['t', 'root-revision']
        ]
      ),
      (
        'patch committer roto',
        1617,
        'patch',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['committer', 'Beto', 'b@e.com', 'ayer', '-180']
        ]
      ),
      (
        'PR sin c',
        1618,
        'pr',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['clone', 'https://e.com/x.git']
        ]
      ),
      (
        'PR sin clone',
        1618,
        'pr',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['c', tip]
        ]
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
          ['branch-name', 'mi rama']
        ]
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
          ['clone', 'https://e.com/x.git']
        ]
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
          ['clone', 'https://e.com/x.git']
        ]
      ),
      (
        'issue sin p',
        1621,
        'issue',
        [
          ['a', coord]
        ]
      ),
      (
        'issue etiqueta repetida',
        1621,
        'issue',
        [
          ['a', coord],
          ['p', ana.publicKey],
          ['t', 'Bug'],
          ['t', 'Bug']
        ]
      ),
      (
        'estado sin root',
        1630,
        '',
        [
          ['e', issue.id],
          ['p', ana.publicKey]
        ]
      ),
      (
        'estado q en cerrado',
        1632,
        '',
        [
          ['e', issue.id, '', 'root'],
          ['p', ana.publicKey],
          ['q', patch.id]
        ]
      ),
      (
        'aplicado merge roto',
        1631,
        '',
        [
          ['e', patch.id, '', 'root'],
          ['p', ana.publicKey],
          ['merge-commit', 'zz']
        ]
      ),
      (
        'grasp http',
        10317,
        '',
        [
          ['g', 'https://grasp.example.com']
        ]
      ),
      (
        'grasp con content',
        10317,
        'hola',
        [
          ['g', 'wss://grasp.example.com']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(beto,
          kind: kind, content: content, tags: tags, createdAt: ahora + 30 + i);
      final ok = await publicar(cBeto, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-34'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q6', {
      'kinds': [30617, 30618, 1617, 1618, 1619, 1621, 1630, 1631, 1632, 10317]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      repo2.id,
      estado2.id,
      patch.id,
      pr.id,
      prUpdate.id,
      issue.id,
      aplicado.id,
      cerrado.id,
      grasp2.id,
    });
    print('guardados solo los 9 válidos vigentes');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(34));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
