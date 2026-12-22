// NIP-03 test over WebSocket: OpenTimestamps attestation
// kind 1040. A `.ots` is built with the real format
// structure (magic, version 1, sha256 digest = sealed id,
// append/sha256 operations and Bitcoin attestation
// with height): gets in live, is stored and
// served by `#e`/`#k`. Also gets in with a pending one
// besides the Bitcoin one (no pending is SHOULD) and
// without relay hint in the `e`. Rejections without storing: without
// `e`/`k`, duplicate `e`/`k`, non-hex64 id, non-ws(s)
// hint, non-decimal `k`, empty/non-base64/non-canonical base64
// content, base64 that is not `.ots`, version 2,
// digest of another event, pending only (without Bitcoin),
// height 0, truncated tree and leftover bytes. A kind 1
// with base64 content is untouched by this validator.
// NIP-11 declares 3 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

List<int> _varuint(int value) {
  final bytes = <int>[];
  var v = value;
  while (true) {
    final b = v & 0x7f;
    v >>= 7;
    if (v == 0) {
      bytes.add(b);
      return bytes;
    }
    bytes.add(b | 0x80);
  }
}

List<int> _varbytes(List<int> data) => [..._varuint(data.length), ...data];

const _magic = [
  0x00, 0x4f, 0x70, 0x65, 0x6e, 0x54, 0x69, 0x6d, //
  0x65, 0x73, 0x74, 0x61, 0x6d, 0x70, 0x73, 0x00,
  0x00, 0x50, 0x72, 0x6f, 0x6f, 0x66, 0x00, 0xbf,
  0x89, 0xe2, 0xe8, 0x84, 0xe8, 0x92, 0x94,
];

List<int> _bitcoin(int height) => [
  0x00,
  0x05,
  0x88,
  0x96,
  0x0d,
  0x73,
  0xd7,
  0x19,
  0x01,
  ..._varbytes(_varuint(height)),
];

List<int> _pending(String uri) => [
  0x00,
  0x83,
  0xdf,
  0xe3,
  0x0d,
  0x2e,
  0xf9,
  0x0c,
  0x8e,
  ..._varbytes(_varbytes(utf8.encode(uri))),
];

/// Complete `.ots` sealing [id]: 32-byte append,
/// sha256 and the given tree (by default, Bitcoin 810391).
String ots(String id, {List<int>? tree, int version = 1, List<int>? digest}) {
  final bytes = <int>[
    ..._magic,
    ..._varuint(version),
    0x08,
    ...(digest ?? hexToBytes(id)),
    ...(tree ??
        [
          0xf0, ..._varbytes(List.filled(32, 0xab)), // append
          0x08, // sha256
          ..._bitcoin(810391),
        ]),
  ];
  return base64Encode(bytes);
}

void main() {
  test('NIP-03: OpenTimestamps attestation kind 1040', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final reader = await rt.connect();
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // The sealed event: a regular Ana note.
    final note = Event.create(
      ana,
      kind: 1,
      content: 'esto existía en el bloque 810391',
      tags: [],
      createdAt: now,
    );
    expect((await publish(cAna, note))[2], isTrue);

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1040],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Future<Event> liveReceived(Event ev, dynamic conn) async {
      expect((await publish(conn, ev))[2], isTrue, reason: ev.content);
      final m = await reader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Spec shape: e with relay hint, k and .ots.
    final seal = await liveReceived(
      Event.create(
        beto,
        kind: 1040,
        content: ots(note.id),
        tags: [
          ['e', note.id, 'wss://relay.example'],
          ['k', '1'],
        ],
        createdAt: now + 1,
      ),
      cBeto,
    );

    // Without relay hint and with pending besides Bitcoin:
    // the spec SHOULD does not block.
    final withPending = await liveReceived(
      Event.create(
        ana,
        kind: 1040,
        content: ots(
          note.id,
          tree: [
            0xff,
            ..._pending('https://alice.btc.calendar.opentimestamps.org'),
            ..._bitcoin(810391),
          ],
        ),
        tags: [
          ['e', note.id],
          ['k', '1'],
        ],
        createdAt: now + 2,
      ),
      cAna,
    );
    reader.send(['CLOSE', 'vivo']);

    // Served by #e (seals of an event) and by #k.
    var r = await reqUntilEose(reader, 'por-e', {
      'kinds': [1040],
      '#e': [note.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {seal.id, withPending.id});
    r = await reqUntilEose(reader, 'por-k', {
      'kinds': [1040],
      '#k': ['1'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {seal.id, withPending.id});

    final good = ots(note.id);
    final invalid = <(String, String, List<List<String>>)>[
      (
        'sin e',
        good,
        [
          ['k', '1'],
        ],
      ),
      (
        'sin k',
        good,
        [
          ['e', note.id],
        ],
      ),
      (
        'e duplicado',
        good,
        [
          ['e', note.id],
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'k duplicado',
        good,
        [
          ['e', note.id],
          ['k', '1'],
          ['k', '1'],
        ],
      ),
      (
        'id no hex64',
        good,
        [
          ['e', 'xyz'],
          ['k', '1'],
        ],
      ),
      (
        'hint no ws',
        good,
        [
          ['e', note.id, 'https://relay.example'],
          ['k', '1'],
        ],
      ),
      (
        'k no decimal',
        good,
        [
          ['e', note.id],
          ['k', 'uno'],
        ],
      ),
      (
        'k con cero de más',
        good,
        [
          ['e', note.id],
          ['k', '01'],
        ],
      ),
      (
        'content vacío',
        '',
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'no base64',
        'esto no es base64!!',
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'base64 no canónico',
        '$good\n',
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'base64 que no es .ots',
        base64Encode(utf8.encode('hola')),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'versión 2',
        ots(note.id, version: 2),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'digest de otro evento',
        ots(note.id, digest: hexToBytes(seal.id)),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'solo pendiente',
        ots(
          note.id,
          tree: _pending('https://alice.btc.calendar.opentimestamps.org'),
        ),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'altura 0',
        ots(note.id, tree: _bitcoin(0)),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'árbol truncado',
        base64Encode(base64Decode(good).sublist(0, 70)),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
      (
        'bytes sobrantes',
        base64Encode([...base64Decode(good), 0x00]),
        [
          ['e', note.id],
          ['k', '1'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 1040,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-03'), reason: name);
    }

    // A kind 1 with base64 content is not NIP-03's business.
    final noteB64 = Event.create(
      ana,
      kind: 1,
      content: good,
      tags: [],
      createdAt: now + 40,
    );
    expect((await publish(cAna, noteB64))[2], isTrue);

    // Only the two valid seals stored.
    r = await reqUntilEose(reader, 'final', {
      'kinds': [1040],
    });
    expect(r.events.map((e) => e['id']).toSet(), {seal.id, withPending.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(3));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
