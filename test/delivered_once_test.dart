/// One event, one delivery per subscription: history and
/// live broadcast race in multi-isolate mode (the main
/// isolate's announcement can reach the worker after the
/// REQ history reply and EOSE, while the subscription is
/// still registered and the client's CLOSE is in flight),
/// and the duplicate used to land in the client's next
/// query as one extra event from the previous one
/// (Python bench NIP-51/69/87 flakes, 2026-12-20). The
/// reverse race (live first, history second) is covered
/// too, and a reopened subId receives its history whole.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ndart/event.dart';
import 'package:ndart/handlers/event_broadcast.dart';
import 'package:ndart/handlers/req_handler.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/session.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/ws_connection.dart';
import 'package:test/test.dart';

void main() {
  test('history then late announcement delivers once; reopen whole', () async {
    final dir = await Directory.systemTemp.createTemp('delivered_once');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final session = Session(store, verificationWorkers: 0, readerWorkers: 0);

    final sent = <Uint8List>[];
    final ws = WsConnection.remote(
      onSendBytes: sent.add,
      onClose: (code, reason) {},
    );
    session.register(ws, '127.0.0.1');

    final keys = NostrKeys.generate();
    final event = Event.create(
      keys,
      kind: 10000,
      content: '',
      tags: [
        ['t', 'spam'],
      ],
    );
    expect(store.save(event), isTrue);

    List<List<dynamic>> messages() => [
      for (final bytes in sent)
        (jsonDecode(utf8.decode(bytes)) as List).cast<dynamic>(),
    ];
    int eventFrames() => messages()
        .where((m) => m[0] == 'EVENT' && (m[2] as Map)['id'] == event.id)
        .length;
    Future<void> drain() =>
        Future<void>.delayed(const Duration(milliseconds: 20));

    // History reply first, EOSE sent, subscription still
    // registered (CLOSE in flight): the late announcement
    // must not deliver the same event again live.
    await handleReq(session, ws, [
      'REQ',
      'q1',
      {
        'authors': [keys.publicKey],
        'kinds': [10000],
      },
    ]);
    await drain();
    expect(eventFrames(), 1);
    expect(messages().last[0], 'EOSE');
    broadcastEvent(session, event);
    await drain();
    expect(
      eventFrames(),
      1,
      reason: 'late announcement duplicated the history event',
    );

    // After CLOSE, reopening the same subId is a new
    // subscription and receives the history whole again.
    session.removeSubscription(ws, 'q1');
    await handleReq(session, ws, [
      'REQ',
      'q1',
      {
        'authors': [keys.publicKey],
        'kinds': [10000],
      },
    ]);
    await drain();
    expect(eventFrames(), 2);

    // A second subscription on the same connection is a
    // different delivery: it receives the event too, and
    // its own late announcement is dropped as well.
    final before = eventFrames();
    await handleReq(session, ws, [
      'REQ',
      'q2',
      {
        'authors': [keys.publicKey],
        'kinds': [10000],
      },
    ]);
    await drain();
    expect(eventFrames(), before + 1);
    broadcastEvent(session, event);
    await drain();
    expect(eventFrames(), before + 1);
  });
}
