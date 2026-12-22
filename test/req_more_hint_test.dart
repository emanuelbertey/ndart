// NIP-67 `more` hint without COUNT(*) per REQ: it comes from
// requesting limit+1 rows per filter (queryWithMore). The exact
// count only remains for overlap between filters and limit: 0,
// where the extra row is not enough to decide.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

Future<({List<String> ids, List<dynamic> hint})> requestSeveral(
  WsClient c,
  String id,
  List<Map<String, dynamic>> filters,
) async {
  c.send(['REQ', id, ...filters]);
  final ids = <String>[];
  while (true) {
    final m = await c.next();
    if (m[0] == 'AUTH') continue;
    if (m[0] == 'EOSE') {
      c.send(['CLOSE', id]);
      // Complete EOSE: 2 elements, without hint (0c7ef95).
      return (ids: ids, hint: m.length > 2 ? m[2] as List<dynamic> : const []);
    }
    ids.add((m[2] as Map)['id'] as String);
  }
}

void main() {
  test('more by limit+1, complete without hint, overlap and limit 0', () async {
    final t = await start();
    final me = NostrKeys.generate();
    final cli = await t.connect();
    final events = <Event>[];
    for (var i = 0; i < 3; i++) {
      final e = Event.create(
        me,
        kind: 1,
        content: 'n$i',
        createdAt: 1700000000 + i,
      );
      events.add(e);
      await publish(cli, e);
    }
    // limit 2 of 3: there is more, without counting.
    var r = await requestSeveral(cli, 'a', [
      {
        'kinds': [1],
        'limit': 2,
      },
    ]);
    expect(r.ids, hasLength(2));
    expect(r.hint, contains('more'));
    // Everything fits: complete EOSE, without hint.
    r = await requestSeveral(cli, 'b', [
      {
        'kinds': [1],
        'limit': 3,
      },
    ]);
    expect(r.ids, hasLength(3));
    expect(r.hint, isEmpty);
    // Overlap: the +1 of the first filter (the oldest) already comes
    // requested by ids in the second; everything was sent -> no hint,
    // not a false more.
    r = await requestSeveral(cli, 'c', [
      {
        'kinds': [1],
        'limit': 2,
      },
      {
        'ids': [events.first.id],
      },
    ]);
    expect(r.ids.toSet(), hasLength(3));
    expect(r.hint, isEmpty);
    // limit: 0 sends nothing but there are stored -> more.
    r = await requestSeveral(cli, 'd', [
      {
        'kinds': [1],
        'limit': 0,
      },
    ]);
    expect(r.ids, isEmpty);
    expect(r.hint, contains('more'));
    await t.close();
  });
}
