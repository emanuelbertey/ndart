/// Test NIP-29 grupos por WebSocket: create-group 9007 privado/
/// restringido/cerrado, metadata 39000-39003 firmada por el relay,
/// no-miembro no escribe ni lee, join cerrado rechazado, invitación
/// 9009 de un solo uso, chat kind 9 en vivo solo a miembros,
/// moderator solo borra (9005), edit-metadata 9002, previous
/// desconocido rechazado, pins 9010→39005, leave 9022, metadata
/// falsa rechazada y delete-group 9008 que purga. NIP-11 declara 29.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-29: grupo gestionado con membresía y roles', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // admin
    final beto = NostrKeys.generate(); // miembro por invitación
    final carla = NostrKeys.generate(); // moderator
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var dt = 0;
    Event ev(NostrKeys quien, int kind, String contenido,
            List<List<String>> tags) =>
        Event.create(quien,
            kind: kind,
            content: contenido,
            tags: tags,
            createdAt: ahora + (dt++));
    const grupo = 'mate-club';
    List<List<String>> h([List<List<String>> extra = const []]) => [
          ['h', grupo],
          ...extra,
        ];

    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCarla = await rt.conectar();
    await autenticar(cAna, ana);
    await autenticar(cBeto, beto);

    final crear = ev(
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
    final okCrear = await publicar(cAna, crear);
    print('create-group: $okCrear');
    expect(okCrear[2], isTrue);

    // Metadata firmada por el relay (self), no por Ana.
    var r = await pedir(await rt.conectar(), 'meta', {
      'kinds': [39000, 39001, 39002, 39003],
      'authors': [rt.identity.publicKey],
      '#d': [grupo],
    });
    final porKind = {for (final e in r.eventos) e['kind'] as int: e};
    print('metadata kinds: ${porKind.keys.toList()..sort()}');
    expect(porKind.keys.toSet(), {39000, 39001, 39002, 39003});
    expect(porKind[39000]!['tags'], contains(equals(['name', 'Mate Club'])));
    expect(porKind[39000]!['tags'], contains(equals(['private'])));
    expect(porKind[39001]!['tags'],
        contains(equals(['p', ana.publicKey, 'admin'])));
    expect(porKind[39002]!['tags'], contains(equals(['p', ana.publicKey])));
    expect(porKind[39003]!['tags'].toString(), contains('moderator'));

    // No-miembro: no escribe (restricted) y join cerrado sin código no.
    final chatAjeno = ev(beto, 9, 'hola sin ser miembro', h());
    var ok = await publicar(cBeto, chatAjeno);
    print('chat no-miembro: $ok');
    expect(ok[2], isFalse);
    expect(ok[3], contains('restricted:'));
    ok = await publicar(cBeto, ev(beto, 9021, 'quiero entrar', h()));
    print('join cerrado sin código: $ok');
    expect(ok[2], isFalse);
    expect(ok[3], contains('cerrado'));

    // Invitación de un solo uso; el código no se sirve por REQ.
    ok = await publicar(
        cAna,
        ev(
            ana,
            9009,
            '',
            h([
              ['code', 'secreto-123']
            ])));
    expect(ok[2], isTrue);
    r = await pedir(await rt.conectar(), 'invites', {
      'kinds': [9009],
      '#h': [grupo],
    });
    expect(r.eventos, isEmpty, reason: 'el código no se guarda en claro');

    ok = await publicar(
        cBeto,
        ev(
            beto,
            9021,
            '',
            h([
              ['code', 'secreto-123']
            ])));
    print('join con invitación: $ok');
    expect(ok[2], isTrue);
    ok = await publicar(
        cCarla,
        ev(
            carla,
            9021,
            '',
            h([
              ['code', 'secreto-123']
            ])));
    expect(ok[2], isFalse, reason: 'invitación ya usada');

    // Ana escucha el grupo en vivo (autenticada, miembro).
    cAna.enviar([
      'REQ',
      'grupo-vivo',
      {
        'kinds': [9],
        '#h': [grupo]
      }
    ]);
    expect((await cAna.siguiente())[0], 'EOSE');
    // Carla anónima se suscribe pero el privado no le llega ni en
    // historial: EOSE sin eventos.
    final cAnon = await rt.conectar();
    cAnon.enviar([
      'REQ',
      'grupo-anon',
      {
        'kinds': [9, 9000, 9002],
        '#h': [grupo]
      }
    ]);
    // Hay eventos privados ocultos: AUTH + EOSE con pista auth
    // (NIP-67), pero ningún EVENT del grupo.
    expect((await cAnon.siguiente())[0], 'AUTH');
    final eoseAnon = await cAnon.siguiente();
    expect(eoseAnon[0], 'EOSE');
    expect(eoseAnon[2], contains('auth'));

    final chatBeto = ev(beto, 9, 'hola grupo, soy beto', h());
    expect((await publicar(cBeto, chatBeto))[2], isTrue);
    final vivo = await cAna.siguiente();
    print('en vivo grupo: ${vivo[2]['content']}');
    expect(vivo[2]['id'], chatBeto.id);

    // previous desconocido y kind no soportado: rechazados.
    ok = await publicar(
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
    ok = await publicar(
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

    // Carla entra como moderator por put-user de la admin; no
    // puede editar metadata, sí borrar el mensaje de Beto.
    ok = await publicar(
        cAna,
        ev(
            ana,
            9000,
            '',
            h([
              ['p', carla.publicKey, 'moderator']
            ])));
    expect(ok[2], isTrue);
    ok = await publicar(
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
    ok = await publicar(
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
    r = await pedir(cBeto, 'tras-borrado', {
      'kinds': [9],
      '#h': [grupo],
    });
    expect(r.eventos, isEmpty, reason: 'mensaje borrado del grupo');

    // Admin edita metadata (estado completo) y fija un pin.
    final notaAna = ev(ana, 1, 'nota fijada del grupo', h());
    expect((await publicar(cAna, notaAna))[2], isTrue);
    ok = await publicar(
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
    ok = await publicar(
        cAna,
        ev(
            ana,
            9010,
            '',
            h([
              ['e', notaAna.id]
            ])));
    expect(ok[2], isTrue);
    r = await pedir(await rt.conectar(), 'meta2', {
      'kinds': [39000, 39005],
      '#d': [grupo],
    });
    final meta2 = {for (final e in r.eventos) e['kind'] as int: e};
    expect(meta2[39000]!['tags'], contains(equals(['name', 'Mate Club 2'])));
    expect(meta2[39005]!['tags'], contains(equals(['e', notaAna.id])));

    // Metadata falsa firmada por un usuario: rechazada.
    ok = await publicar(
        cBeto,
        ev(beto, 39000, '', [
          ['d', grupo],
          ['name', 'Falso'],
        ]));
    expect(ok[2], isFalse);
    expect(ok[3], contains('solo lo firma el relay'));

    // Beto se va: deja de ser miembro y ya no escribe.
    ok = await publicar(cBeto, ev(beto, 9022, 'me voy', h()));
    print('leave: $ok');
    expect(ok[2], isTrue);
    ok = await publicar(cBeto, ev(beto, 9, 'sigo acá?', h()));
    expect(ok[2], isFalse);
    r = await pedir(await rt.conectar(), 'miembros', {
      'kinds': [39002],
      '#d': [grupo],
    });
    final miembros = [
      for (final t in r.eventos.single['tags'] as List)
        if ((t as List)[0] == 'p') t[1]
    ];
    print('miembros finales: $miembros');
    expect(miembros, containsAll([ana.publicKey, carla.publicKey]));
    expect(miembros, isNot(contains(beto.publicKey)));

    // Delete-group purga historia y metadata.
    cAna.enviar(['CLOSE', 'grupo-vivo']);
    ok = await publicar(cAna, ev(ana, 9008, '', h()));
    print('delete-group: $ok');
    expect(ok[2], isTrue);
    r = await pedir(await rt.conectar(), 'tras-delete', {
      '#h': [grupo],
    });
    expect(r.eventos, isEmpty);
    r = await pedir(await rt.conectar(), 'meta-borrada', {
      'kinds': [39000, 39001, 39002, 39003, 39005],
      '#d': [grupo],
    });
    expect(r.eventos, isEmpty);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(29));
  });
}
