/// Conformidad NIP-01 al detalle (spec en referencia/nips/01.md):
/// escapes de serialización, hex64 exacto en filtros, CLOSED al
/// rechazar REQ, OK al rechazar EVENT, limit 0, listas vacías,
/// reemplazo de suscripción y de reemplazables con empate.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('serialización: solo escapes NIP-01, resto verbatim', () {
    final s = Event.serialize('ab', 1, 1, const [], 'a\u0001b\n"c\\d');
    expect(s, '[0,"ab",1,1,[],"a\u0001b\\n\\"c\\\\d"]');
  });

  test('serialización: todos los escapes y verbatim en tags', () {
    // \r \t \b \f escapan; \u000b (tab vertical), \u007f y el
    // unicode (incl. pares subrogados) van verbatim. También en
    // los tags, no solo en el contenido.
    final s = Event.serialize(
        'ab',
        1,
        1,
        const [
          ['t', 'x\ny']
        ],
        '\r\t\b\f\u000b\u007fá🚀');
    expect(
        s,
        '[0,"ab",1,1,[["t","x\\ny"]],'
        '"\\r\\t\\b\\f\u000b\u007fá🚀"]');
    // Sin especiales y vacío: solo comillas.
    expect(Event.serialize('ab', 1, 1, const [], ''), '[0,"ab",1,1,[],""]');
  });

  test('serialización: muchos tags contra la referencia', () {
    // La serialización arma todo en un StringBuffer; debe
    // dar byte a byte lo mismo que la referencia campo a
    // campo, con tags de varios valores, vacíos y escapes.
    String esc(String s) {
      var especial = false;
      for (var i = 0; i < s.length; i++) {
        final c = s.codeUnitAt(i);
        if (c < 0x20 || c == 0x22 || c == 0x5C) especial = true;
      }
      if (!especial) return '"$s"';
      final e = s
          .replaceAll(r'\', r'\\')
          .replaceAll('"', r'\"')
          .replaceAll('\n', r'\n')
          .replaceAll('\r', r'\r')
          .replaceAll('\t', r'\t')
          .replaceAll('\b', r'\b')
          .replaceAll('\f', r'\f');
      return '"$e"';
    }

    final tags = [
      ['e', 'a' * 64, '', 'root'],
      ['p', 'b' * 64],
      ['t', 'con "comillas" y \\ barra'],
      ['emoji', '🚀', 'https://ejemplo.com/x.png'],
      ['vacio'],
    ];
    final contenido = 'línea1\nlínea2 "citada" \\ áéí';
    final referencia = '[0,${esc('cd')},42,1,'
        '[${tags.map((t) => '[${t.map(esc).join(',')}]').join(',')}],'
        '${esc(contenido)}]';
    expect(Event.serialize('cd', 42, 1, tags, contenido), referencia);
  });

  test('computeId: bytes directos, igual que sha256(utf8(serialize))', () {
    // computeId escribe la serialización directo en bytes
    // (escapes NIP-01 y UTF-8 a mano); debe dar el mismo id
    // que la referencia, también con controles verbatim,
    // unicode, subrogados sueltos (utf8.encode los pasa a
    // U+FFFD), enteros negativos y largos que hacen crecer
    // el buffer.
    String referencia(String pk, int ts, int kind, List<List<String>> tags,
            String contenido) =>
        sha256
            .convert(
                utf8.encode(Event.serialize(pk, ts, kind, tags, contenido)))
            .toString();
    final casos = <(String, int, int, List<List<String>>, String)>[
      (
        'a' * 64,
        1700000000,
        1,
        [
          ['e', 'b' * 64]
        ],
        'hola'
      ),
      ('', 0, 0, [], ''),
      (
        'pk',
        -1,
        -5,
        [
          ['']
        ],
        '\u0000\u0001\u001f\u007f'
      ),
      (
        'a' * 64,
        1700000000,
        1,
        [
          ['t', 'ñ']
        ],
        'hola ñandú 🦙 é'
      ),
      ('a' * 64, 1700000000, 1, [], 'con "comillas" \\ y\nsalto\r\t\b\f'),
      ('a' * 64, 1700000000, 1, [], 'suelto \ud800 fin'),
      ('a' * 64, 1700000000, 1, [], 'suelto \udc00 fin'),
      ('a' * 64, 1700000000, 1, [], '\ud800\ud800\udc00'),
      ('a' * 64, -9223372036854775808, 65535, [], 'x'),
      (
        'p' * 500,
        9999999999,
        65535,
        [
          ['a' * 300, 'b' * 300]
        ],
        'y' * 300
      ),
      (
        'a' * 64,
        1700000000,
        1,
        [
          ['t', '🦙' * 100]
        ],
        '🦙' * 200
      ),
      (
        'a' * 64,
        1700000000,
        1,
        [
          ['e', 'b' * 64]
        ],
        'x' * 10240
      ),
    ];
    for (final (pk, ts, kind, tags, contenido) in casos) {
      expect(Event.computeId(pk, ts, kind, tags, contenido),
          referencia(pk, ts, kind, tags, contenido));
    }
  });

  test('fromJson: copia fiel, independiente y con forma inválida null', () {
    // La copia de tags va a listas pre-dimensionadas; debe
    // dar lo mismo que la referencia, no aliasar las listas
    // de origen y seguir siendo mutable (growable).
    final origen = <String, dynamic>{
      'id': 'a' * 64,
      'pubkey': 'b' * 64,
      'created_at': 1700000000,
      'kind': 1,
      'tags': [
        ['e', 'c' * 64, 'wss://relay.ejemplo.com', 'root'],
        ['t', 'nostr'],
        <String>[],
      ],
      'content': 'hola',
      'sig': 'd' * 128,
    };
    final e = Event.fromJson(origen)!;
    expect(e.id, 'a' * 64);
    expect(e.pubkey, 'b' * 64);
    expect(e.createdAt, 1700000000);
    expect(e.kind, 1);
    expect(e.content, 'hola');
    expect(e.sig, 'd' * 128);
    expect(e.tags, [
      ['e', 'c' * 64, 'wss://relay.ejemplo.com', 'root'],
      ['t', 'nostr'],
      <String>[],
    ]);
    // Mutar el origen no toca el evento, y las copias crecen.
    (origen['tags'] as List).add(['p', 'e' * 64]);
    ((origen['tags'] as List)[0] as List).add('extra');
    expect(e.tags.length, 3);
    expect(e.tags[0].length, 4);
    e.tags.add(['p', 'f' * 64]);
    e.tags[0].add('extra');
    expect(e.tags.length, 4);
    expect(e.tags[0].length, 5);
    // Sin tags y formas inválidas: null, sin lanzar.
    final sinTags = Event.fromJson({...origen, 'tags': <dynamic>[]})!;
    expect(sinTags.tags, isEmpty);
    expect(Event.fromJson(null), isNull);
    expect(Event.fromJson('texto'), isNull);
    expect(Event.fromJson({...origen, 'tags': 'no'}), isNull);
    expect(
        Event.fromJson({
          ...origen,
          'tags': [
            ['e', 42]
          ]
        }),
        isNull);
    expect(
        Event.fromJson({
          ...origen,
          'tags': [42]
        }),
        isNull);
    expect(Event.fromJson({...origen, 'created_at': 1.5}), isNull);
    expect(Event.fromJson({...origen}..remove('sig')), isNull);
  });

  test('conformidad WS NIP-01', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip01');
    final relay = RelayNostr(SqliteStore.open('${dir.path}/relay.db'));
    await relay.listen(port: 0);
    addTearDown(relay.stop);
    final cliente =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final claves = NostrKeys.generate();
    final nota = Event.create(claves, kind: 1, content: 'hola nip01');
    cliente.enviar(['EVENT', nota.toJson()]);
    expect((await cliente.siguiente())[2], isTrue);
    // Duplicado: OK true con prefijo duplicate.
    cliente.enviar(['EVENT', nota.toJson()]);
    final dup = await cliente.siguiente();
    expect(dup[2], isTrue);
    expect(dup[3], startsWith('duplicate:'));
    // EVENT mal formado con id: OK false invalid, no NOTICE.
    cliente.enviar([
      'EVENT',
      {'id': nota.id, 'kind': 'x'}
    ]);
    final mal = await cliente.siguiente();
    expect(mal[0], 'OK');
    expect(mal[2], isFalse);
    expect(mal[3], startsWith('invalid:'));
    // Tag vacío: invalid.
    final tagVacio =
        Event.create(claves, kind: 1, content: 'x', tags: [<String>[]]);
    cliente.enviar(['EVENT', tagVacio.toJson()]);
    expect((await cliente.siguiente())[3], startsWith('invalid:'));

    Future<List<dynamic>> req(String sub, Object filtro) async {
      cliente.enviar(['REQ', sub, filtro]);
      return cliente.siguiente();
    }

    // Prefijo en authors: CLOSED (MUST hex64 exacto).
    var r = await req('s1', {
      'authors': [claves.publicKey.substring(0, 8)]
    });
    expect(r[0], 'CLOSED');
    // #ee no es #<una letra>: CLOSED unsupported.
    r = await req('s2', {
      '#ee': [nota.id]
    });
    expect(r[0], 'CLOSED');
    expect(r[2], startsWith('unsupported:'));
    // REQ sin filtros: CLOSED, no NOTICE.
    cliente.enviar(['REQ', 's3']);
    expect((await cliente.siguiente())[0], 'CLOSED');
    // Lista vacía no matchea nada: EOSE directo.
    r = await req('s4', {'kinds': <int>[]});
    expect(r[0], 'EOSE');
    // limit 0: sin guardados, EOSE, suscripción viva.
    r = await req('s5', {
      'kinds': [1],
      'limit': 0
    });
    expect(r[0], 'EOSE');
    final otra = Event.create(claves, kind: 1, content: 'en vivo');
    cliente.enviar(['EVENT', otra.toJson()]);
    // Llegan OK y EVENT de s4? no (kinds vacío) ni s1/s2/s3
    // (rechazadas): solo s5 en vivo.
    final msgs = [await cliente.siguiente(), await cliente.siguiente()];
    expect(msgs.map((m) => m[0]), containsAll(['OK', 'EVENT']));
    expect(msgs.firstWhere((m) => m[0] == 'EVENT')[1], 's5');
    // REQ rechazado con id existente baja la suscripción vieja.
    r = await req('s5', {
      'authors': ['zz']
    });
    expect(r[0], 'CLOSED');
    final tercera = Event.create(claves, kind: 1, content: 'ya no');
    cliente.enviar(['EVENT', tercera.toJson()]);
    expect((await cliente.siguiente())[0], 'OK'); // sin EVENT s5
  });
}
