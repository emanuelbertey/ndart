// Bounded EVENT processing chain: the exact duplicate
// skips the verification pool and went straight into
// the chain uncapped, so flooding expensive duplicates from
// many connections accumulated work and retained events without
// limit (banco/bench_duplicado_cadena.py). Now
// enqueueEvent rejects at the cap and accepts again
// when the chain drains, without losing order.
import 'dart:async';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/session.dart';
import 'package:test/test.dart';

void main() {
  test('the chain rejects at the cap and accepts when drained', () async {
    final dir = await Directory.systemTemp.createTemp('relay_chain');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final session = Session(store, verificationWorkers: 0, eventChainCap: 3);
    final gate = Completer<void>();
    final order = <int>[];
    // Three jobs: the first blocks the chain, the other
    // two wait behind. The fourth does not get in.
    expect(
      session.enqueueEvent(() async {
        await gate.future;
        order.add(0);
      }),
      isTrue,
    );
    expect(session.enqueueEvent(() async => order.add(1)), isTrue);
    expect(session.enqueueEvent(() async => order.add(2)), isTrue);
    expect(session.eventsInChain, 3);
    expect(session.enqueueEvent(() async => order.add(99)), isFalse);
    expect(session.eventsInChain, 3);
    // When drained, arrival order is kept and there is room.
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(order, [0, 1, 2]);
    expect(session.eventsInChain, 0);
    expect(session.enqueueEvent(() async => order.add(3)), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(order, [0, 1, 2, 3]);
    expect(session.eventsInChain, 0);
    store.close();
    await dir.delete(recursive: true);
  });

  test('the duplicate only takes half; the new one still gets in', () async {
    final dir = await Directory.systemTemp.createTemp('relay_chain_dup');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final session = Session(store, verificationWorkers: 0, eventChainCap: 4);
    final gate = Completer<void>();
    // Two duplicates fill their half (cap 4 ~/ 2).
    expect(session.enqueueEvent(() => gate.future, isDuplicate: true), isTrue);
    expect(session.enqueueEvent(() async {}, isDuplicate: true), isTrue);
    expect(session.enqueueEvent(() async {}, isDuplicate: true), isFalse);
    // The other half stays free for new events.
    expect(session.enqueueEvent(() async {}), isTrue);
    expect(session.enqueueEvent(() async {}), isTrue);
    expect(session.enqueueEvent(() async {}), isFalse);
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(session.eventsInChain, 0);
    store.close();
    await dir.delete(recursive: true);
  });

  test('a job that blows up does not leave the counter stuck', () async {
    final dir = await Directory.systemTemp.createTemp('relay_chain_err');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final session = Session(store, verificationWorkers: 0, eventChainCap: 1);
    expect(session.enqueueEvent(() async => throw StateError('boom')), isTrue);
    expect(session.enqueueEvent(() async {}), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(session.eventsInChain, 0);
    expect(session.enqueueEvent(() async {}), isTrue);
    store.close();
    await dir.delete(recursive: true);
  });
}
