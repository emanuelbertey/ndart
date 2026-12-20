/// NIP-01 conformance in detail (spec in referencia/nips/01.md):
/// serialization escapes, exact hex64 in filters, CLOSED on
/// rejecting REQ, OK on rejecting EVENT, limit 0, empty lists,
/// subscription and replaceable replacement with ties.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('serialization: only NIP-01 escapes, rest verbatim', () {
    final s = Event.serialize('ab', 1, 1, const [], 'a\u0001b\n"c\\d');
    expect(s, '[0,"ab",1,1,[],"a\u0001b\\n\\"c\\\\d"]');
  });

  test('serialization: all escapes and verbatim in tags', () {
    // \r \t \b \f escape; \u000b (vertical tab), \u007f and
    // unicode (incl. surrogate pairs) go verbatim. Also in
    // tags, not only in content.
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
    // Without specials and empty: only quotes.
    expect(Event.serialize('ab', 1, 1, const [], ''), '[0,"ab",1,1,[],""]');
  });

  test('serialization: many tags against the reference', () {
    // Serialization builds everything in a StringBuffer; must
    // give byte for byte the same as the field-by-field
    // reference, with multi-value tags, empties and escapes.
    String esc(String s) {
      var special = false;
      for (var i = 0; i < s.length; i++) {
        final c = s.codeUnitAt(i);
        if (c < 0x20 || c == 0x22 || c == 0x5C) special = true;
      }
      if (!special) return '"$s"';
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
      ['empty'],
    ];
    final content = 'línea1\nlínea2 "citada" \\ áéí';
    final reference = '[0,${esc('cd')},42,1,'
        '[${tags.map((t) => '[${t.map(esc).join(',')}]').join(',')}],'
        '${esc(content)}]';
    expect(Event.serialize('cd', 42, 1, tags, content), reference);
  });

  test('computeId: direct bytes, same as sha256(utf8(serialize))', () {
    // computeId writes the serialization directly in bytes
    // (NIP-01 escapes and hand UTF-8); must give the same id
    // as the reference, also with verbatim controls,
    // unicode, lone surrogates (utf8.encode turns them into
    // U+FFFD), negative and long integers that grow
    // the buffer.
    String reference(String pk, int ts, int kind, List<List<String>> tags,
            String content) =>
        sha256
            .convert(
                utf8.encode(Event.serialize(pk, ts, kind, tags, content)))
            .toString();
    final testCases = <(String, int, int, List<List<String>>, String)>[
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
    for (final (pk, ts, kind, tags, content) in testCases) {
      expect(Event.computeId(pk, ts, kind, tags, content),
          reference(pk, ts, kind, tags, content));
    }
  });

  test('fromJson: faithful copy, independent and invalid shape null', () {
    // The tags copy goes to pre-sized lists; must
    // give the same as the reference, not alias the source
    // lists and stay mutable (growable).
    final origin = <String, dynamic>{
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
    final e = Event.fromJson(origin)!;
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
    // Mutating the source does not touch the event, and copies grow.
    (origin['tags'] as List).add(['p', 'e' * 64]);
    ((origin['tags'] as List)[0] as List).add('extra');
    expect(e.tags.length, 3);
    expect(e.tags[0].length, 4);
    e.tags.add(['p', 'f' * 64]);
    e.tags[0].add('extra');
    expect(e.tags.length, 4);
    expect(e.tags[0].length, 5);
    // Without tags and invalid shapes: null, without throwing.
    final withoutTags = Event.fromJson({...origin, 'tags': <dynamic>[]})!;
    expect(withoutTags.tags, isEmpty);
    expect(Event.fromJson(null), isNull);
    expect(Event.fromJson('texto'), isNull);
    expect(Event.fromJson({...origin, 'tags': 'no'}), isNull);
    expect(
        Event.fromJson({
          ...origin,
          'tags': [
            ['e', 42]
          ]
        }),
        isNull);
    expect(
        Event.fromJson({
          ...origin,
          'tags': [42]
        }),
        isNull);
    expect(Event.fromJson({...origin, 'created_at': 1.5}), isNull);
    expect(Event.fromJson({...origin}..remove('sig')), isNull);
  });

  test('NIP-01 WS conformance', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip01');
    final relay = RelayNostr(SqliteStore.open('${dir.path}/relay.db'));
    await relay.listen(port: 0);
    addTearDown(relay.stop);
    final client =
        WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final keys = NostrKeys.generate();
    final note = Event.create(keys, kind: 1, content: 'hola nip01');
    client.send(['EVENT', note.toJson()]);
    expect((await client.next())[2], isTrue);
    // Duplicate: OK true with duplicate prefix.
    client.send(['EVENT', note.toJson()]);
    final dup = await client.next();
    expect(dup[2], isTrue);
    expect(dup[3], startsWith('duplicate:'));
    // Malformed EVENT with id: OK false invalid, not NOTICE.
    client.send([
      'EVENT',
      {'id': note.id, 'kind': 'x'}
    ]);
    final bad = await client.next();
    expect(bad[0], 'OK');
    expect(bad[2], isFalse);
    expect(bad[3], startsWith('invalid:'));
    // Empty tag: invalid.
    final emptyTag =
        Event.create(keys, kind: 1, content: 'x', tags: [<String>[]]);
    client.send(['EVENT', emptyTag.toJson()]);
    expect((await client.next())[3], startsWith('invalid:'));

    Future<List<dynamic>> req(String sub, Object filter) async {
      client.send(['REQ', sub, filter]);
      return client.next();
    }

    // Prefix in authors: CLOSED (MUST exact hex64).
    var r = await req('s1', {
      'authors': [keys.publicKey.substring(0, 8)]
    });
    expect(r[0], 'CLOSED');
    // #ee is not #<one letter>: CLOSED unsupported.
    r = await req('s2', {
      '#ee': [note.id]
    });
    expect(r[0], 'CLOSED');
    expect(r[2], startsWith('unsupported:'));
    // REQ without filters: CLOSED, not NOTICE.
    client.send(['REQ', 's3']);
    expect((await client.next())[0], 'CLOSED');
    // Empty list matches nothing: direct EOSE.
    r = await req('s4', {'kinds': <int>[]});
    expect(r[0], 'EOSE');
    // limit 0: no stored, EOSE, subscription alive.
    r = await req('s5', {
      'kinds': [1],
      'limit': 0
    });
    expect(r[0], 'EOSE');
    final other = Event.create(keys, kind: 1, content: 'en vivo');
    client.send(['EVENT', other.toJson()]);
    // OK and EVENT from s4 arrive? no (empty kinds) nor s1/s2/s3
    // (rejected): only s5 live.
    final msgs = [await client.next(), await client.next()];
    expect(msgs.map((m) => m[0]), containsAll(['OK', 'EVENT']));
    expect(msgs.firstWhere((m) => m[0] == 'EVENT')[1], 's5');
    // Rejected REQ with existing id drops the old subscription.
    r = await req('s5', {
      'authors': ['zz']
    });
    expect(r[0], 'CLOSED');
    final third = Event.create(keys, kind: 1, content: 'ya no');
    client.send(['EVENT', third.toJson()]);
    expect((await client.next())[0], 'OK'); // no EVENT s5
  });
}
