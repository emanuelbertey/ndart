/// Test NIP-CD por WebSocket: el servicio publica la
/// definición 31992 del ejemplo de la spec (`/ban` con arg
/// pubkey requerido + text opcional, alcances kind/tag/
/// relay), la edita y reemplaza por `d` (la vieja no pisa,
/// otro `d` convive); una usuaria instala el comando en su
/// lista 10992 y lo invoca en un chat kind 9 con calificador
/// `@nostr:npub…`, en vivo y por REQ `#a`/`#h`. La librería
/// de ejecutor parsea la invocación contra la definición y
/// comprueba el alcance; texto que no parsea entra igual
/// como nota común. Rechazos sin guardar ni pisar la
/// definición válida: sin `d`, `command` con `/`/blanco/`@`,
/// sin title/description, arg de tipo desconocido, enum sin
/// opciones, no-enum con opciones, required tras optional,
/// dos opcionales no-texto, text no último, nombre de arg
/// repetido, alcance `kind:`/`author:`/`relay:`/desconocido/
/// repetido e instalados 10992 a otro kind, con hint no
/// ws(s) o repetidos. NIP-11 declara CD en extensiones
/// (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/comando_slash.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-CD: definición 31992, instalados 10992, invocación', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final servicio = NostrKeys.generate();
    final usuaria = NostrKeys.generate();
    final molesto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cServicio = await rt.conectar();
    final cUsuaria = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [31992, 9]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    List<List<String>> tagsBan(String titulo) => [
          ['d', '8f2c1a'],
          ['command', 'ban'],
          ['title', titulo],
          [
            'description',
            'Removes a user. Reply to a message to ban its author.'
          ],
          ['arg', 'target', 'pubkey', 'required', 'Who to ban'],
          ['arg', 'reason', 'text', 'optional', 'Why'],
          ['s', 'kind:9'],
          ['s', 'kind:11'],
          ['s', 'tag:h:62af9b0'],
          ['s', 'relay:wss://relay.example'],
        ];
    final def = Event.create(servicio,
        kind: 31992,
        content: '',
        tags: tagsBan('Ban a user'),
        createdAt: ahora);
    expect((await publicar(cServicio, def))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], def.id);

    // Edición: mismo autor+kind+d reemplaza; la vieja no pisa.
    final def2 = Event.create(servicio,
        kind: 31992,
        content: '',
        tags: tagsBan('Ban a user (v2)'),
        createdAt: ahora + 10);
    expect((await publicar(cServicio, def2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], def2.id);
    final defVieja = Event.create(servicio,
        kind: 31992, content: '', tags: tagsBan('Viejo'), createdAt: ahora + 5);
    expect((await publicar(cServicio, defVieja))[2], isTrue);

    // Otro `d` del mismo servicio convive: /poll con enum,
    // bool y number para ejercitar el parser tipado.
    final defPoll = Event.create(servicio,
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
        createdAt: ahora + 11);
    expect((await publicar(cServicio, defPoll))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], defPoll.id);

    // Instalados: lista 10992 con `a` a la definición.
    final coord = '31992:${servicio.publicKey}:8f2c1a';
    final instalados = Event.create(usuaria,
        kind: 10992,
        content: '',
        tags: [
          ['a', coord, 'wss://relay.example'],
          ['a', '31992:${servicio.publicKey}:poll1'],
        ],
        createdAt: ahora + 12);
    expect((await publicar(cUsuaria, instalados))[2], isTrue);

    // Invocación: texto plano en kind 9 del grupo del alcance,
    // con calificador y arg pubkey en forma nostr:npub.
    final invocacion = Event.create(usuaria,
        kind: 9,
        content: '/ban@nostr:${encodeNpub(servicio.publicKey)} '
            'nostr:${encodeNpub(molesto.publicKey)} '
            'repeatedly spamming links',
        tags: [
          ['h', '62af9b0']
        ],
        createdAt: ahora + 13);
    expect((await publicar(cUsuaria, invocacion))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], invocacion.id);
    cLector.enviar(['CLOSE', 'vivo']);

    // Texto que no parsea entra igual, como nota común.
    for (final (i, texto) in [
      ' /ban no empieza en 0',
      '/banana no es /ban',
      '/ban sin argumentos',
    ].indexed) {
      final nota = Event.create(usuaria,
          kind: 1, content: texto, tags: [], createdAt: ahora + 14 + i);
      expect((await publicar(cUsuaria, nota))[2], isTrue, reason: texto);
    }

    var pedido = await pedir(cLector, 'defs', {
      'kinds': [31992],
      'authors': [servicio.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']).toSet(), {def2.id, defPoll.id});
    pedido = await pedir(cLector, 'inst', {
      'kinds': [10992],
      '#a': [coord]
    });
    expect(pedido.eventos.map((e) => e['id']), [instalados.id]);
    pedido = await pedir(cLector, 'inv', {
      'kinds': [9],
      '#h': ['62af9b0']
    });
    expect(pedido.eventos.map((e) => e['id']), [invocacion.id]);
    print('CD: definición reemplaza, instalados e invocación OK');

    // Librería de ejecutor: parseo + alcance contra def2.
    final definicion = DefinicionSlash.desdeEvento(def2);
    expect(definicion.comando, 'ban');
    expect(
        alcanceSlashIncluye(definicion, invocacion,
            urlRelay: 'wss://relay.example'),
        isTrue);
    // Sin saber el relay, el alcance relay: no incluye.
    expect(alcanceSlashIncluye(definicion, invocacion), isFalse);
    // Kind fuera de alcance y grupo distinto quedan fuera.
    final notaKind1 = Event.create(usuaria,
        kind: 1,
        content: invocacion.content,
        tags: [
          ['h', '62af9b0']
        ],
        createdAt: ahora + 20);
    expect(
        alcanceSlashIncluye(definicion, notaKind1,
            urlRelay: 'wss://relay.example'),
        isFalse);
    final otroGrupo = Event.create(usuaria,
        kind: 9,
        content: invocacion.content,
        tags: [
          ['h', 'otro']
        ],
        createdAt: ahora + 21);
    expect(
        alcanceSlashIncluye(definicion, otroGrupo,
            urlRelay: 'wss://relay.example'),
        isFalse);

    final valores = invocacionSlash(definicion, invocacion);
    expect(valores?['target'], 'nostr:${encodeNpub(molesto.publicKey)}');
    expect(valores?['reason'], 'repeatedly spamming links');
    // Calificador pelado y target hex también parsean; sin
    // reason (opcional) también.
    final pelada = Event.create(usuaria,
        kind: 9,
        content: '/ban@${encodeNpub(servicio.publicKey)} '
            '${molesto.publicKey}',
        tags: [
          ['h', '62af9b0']
        ],
        createdAt: ahora + 22);
    expect(invocacionSlash(definicion, pelada), {'target': molesto.publicKey});
    // Calificador a otro ejecutor, falta el requerido y
    // /banana no son invocación de esta definición.
    final ajena = Event.create(usuaria,
        kind: 9,
        content: '/ban@nostr:${encodeNpub(molesto.publicKey)} '
            '${molesto.publicKey} x',
        tags: [],
        createdAt: ahora + 23);
    expect(invocacionSlash(definicion, ajena), isNull);
    final sinTarget = Event.create(usuaria,
        kind: 9, content: '/ban', tags: [], createdAt: ahora + 24);
    expect(invocacionSlash(definicion, sinTarget), isNull);
    final banana = Event.create(usuaria,
        kind: 9,
        content: '/banana ${molesto.publicKey}',
        tags: [],
        createdAt: ahora + 25);
    expect(invocacionSlash(definicion, banana), isNull);

    // /poll: enum fuera de opciones y token de más no parsean.
    final defPollP = DefinicionSlash.desdeEvento(defPoll);
    Event invPoll(String content, int t) => Event.create(usuaria,
        kind: 9, content: content, tags: [], createdAt: t);
    expect(
        invocacionSlash(defPollP, invPoll('/poll mate abierta 3', ahora + 26)),
        {'tema': 'mate', 'modo': 'abierta', 'dias': '3'});
    expect(invocacionSlash(defPollP, invPoll('/poll mate secreta', ahora + 27)),
        isNull);
    expect(
        invocacionSlash(
            defPollP, invPoll('/poll mate abierta 3 extra', ahora + 28)),
        isNull);
    print('CD: parser de invocación y alcance OK');

    // Rechazos: no se guardan ni pisan la definición válida.
    List<List<String>> sin(String nombre) =>
        tagsBan('Ban a user').where((t) => t[0] != nombre).toList();
    final invalidos = <(String, NostrKeys, int, List<List<String>>)>[
      ('31992 sin d', servicio, 31992, sin('d')),
      (
        '31992 command con /',
        servicio,
        31992,
        [
          for (final t in tagsBan('X'))
            t[0] == 'command' ? ['command', '/ban'] : t
        ]
      ),
      (
        '31992 command con @',
        servicio,
        31992,
        [
          for (final t in tagsBan('X'))
            t[0] == 'command' ? ['command', 'ban@x'] : t
        ]
      ),
      ('31992 sin title', servicio, 31992, sin('title')),
      ('31992 sin description', servicio, 31992, sin('description')),
      (
        '31992 arg tipo desconocido',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'x', 'magia', 'required', 'X'],
        ]
      ),
      (
        '31992 enum sin opciones',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'modo', 'enum', 'required', 'Modo'],
        ]
      ),
      (
        '31992 no-enum con opciones',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'tema', 'word', 'required', 'Tema', 'mate'],
        ]
      ),
      (
        '31992 required tras optional',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'a', 'word', 'optional', 'A'],
          ['arg', 'b', 'word', 'required', 'B'],
        ]
      ),
      (
        '31992 dos opcionales no-texto',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'a', 'word', 'optional', 'A'],
          ['arg', 'b', 'number', 'optional', 'B'],
        ]
      ),
      (
        '31992 text no último',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'texto', 'text', 'optional', 'Texto'],
          ['arg', 'b', 'word', 'optional', 'B'],
        ]
      ),
      (
        '31992 arg nombre repetido',
        servicio,
        31992,
        [
          ...sin('arg'),
          ['arg', 'a', 'word', 'required', 'A'],
          ['arg', 'a', 'number', 'required', 'Otra'],
        ]
      ),
      (
        '31992 alcance kind roto',
        servicio,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'kind:abc'],
        ]
      ),
      (
        '31992 alcance author no hex64',
        servicio,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'author:xyz'],
        ]
      ),
      (
        '31992 alcance relay no ws',
        servicio,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'relay:https://relay.example'],
        ]
      ),
      (
        '31992 alcance desconocido',
        servicio,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'grupo:62af9b0'],
        ]
      ),
      (
        '31992 alcance repetido',
        servicio,
        31992,
        [
          ...tagsBan('X'),
          ['s', 'kind:9'],
        ]
      ),
      (
        '10992 a a otro kind',
        usuaria,
        10992,
        [
          ['a', '30023:${servicio.publicKey}:articulo'],
        ]
      ),
      (
        '10992 hint no ws',
        usuaria,
        10992,
        [
          ['a', coord, 'https://relay.example'],
        ]
      ),
      (
        '10992 instalado repetido',
        usuaria,
        10992,
        [
          ['a', coord],
          ['a', coord, 'wss://relay.example'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, claves, kind, tags) = invalidos[i];
      final ev = Event.create(claves,
          kind: kind, content: '', tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cServicio, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-CD'), reason: nombre);
    }
    print('CD: ${invalidos.length} rechazos sin guardar');

    pedido = await pedir(cLector, 'defs2', {
      'kinds': [31992],
      'authors': [servicio.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']).toSet(), {def2.id, defPoll.id});
    pedido = await pedir(cLector, 'inst2', {
      'kinds': [10992],
      'authors': [usuaria.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']), [instalados.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('CD'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
