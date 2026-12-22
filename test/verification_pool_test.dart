/// Schnorr verification isolate pool: valid and invalid
/// signatures in parallel, bounded queue with rejection,
/// local fallback after close, and relay processing order
/// (duplicate, replaceable and deletion never jump ahead
/// even though signatures finish in any order).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/verification_pool.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

Event _note(NostrKeys keys, String text, {int? created}) =>
    Event.create(keys, kind: 1, content: text, createdAt: created);

Event _badSig(Event e) => Event(
  id: e.id,
  pubkey: e.pubkey,
  createdAt: e.createdAt,
  kind: e.kind,
  tags: e.tags,
  content: e.content,
  sig: '00' * 64,
);

void main() {
  test('pool verifies in parallel and rejects a bad signature', () async {
    final pool = VerificationPool(workers: 3, queueCap: 64);
    addTearDown(pool.close);
    final keys = NostrKeys.generate();
    final events = [for (var i = 0; i < 30; i++) _note(keys, 'n$i')];
    final results = await Future.wait([
      for (final e in events) pool.verify(e.pubkey, e.id, e.sig)!,
      pool.verify(events[0].pubkey, events[0].id, '00' * 64)!,
    ]);
    expect(results.where((r) => r == SignatureResult.valid), hasLength(30));
    expect(results.last, SignatureResult.invalid);
    expect(pool.ready, 3);
    expect(pool.inFlight, 0);
  });

  test('full queue returns null without queueing (backpressure)', () async {
    // 1 worker and queue 0: the second simultaneous job does
    // not get in; it is rejected at once instead of piling up.
    final pool = VerificationPool(workers: 1, queueCap: 0);
    addTearDown(pool.close);
    final keys = NostrKeys.generate();
    final e = _note(keys, 'uno');
    final first = pool.verify(e.pubkey, e.id, e.sig);
    expect(first, isNotNull);
    expect(pool.verify(e.pubkey, e.id, e.sig), isNull);
    expect(await first, SignatureResult.valid);
    // Once the slot frees up, the next one does get in.
    expect(await pool.verify(e.pubkey, e.id, e.sig), SignatureResult.valid);
  });

  test('disabled and closed verify locally (fallback)', () async {
    final keys = NostrKeys.generate();
    final e = _note(keys, 'local');
    final off = VerificationPool(workers: 0);
    expect(await off.verify(e.pubkey, e.id, e.sig), SignatureResult.valid);
    expect(
      await off.verify(e.pubkey, e.id, '00' * 64),
      SignatureResult.invalid,
    );
    final pool = VerificationPool(workers: 2);
    expect(await pool.verify(e.pubkey, e.id, e.sig), SignatureResult.valid);
    await pool.close();
    // After close, verify neither hangs nor accepts blindly:
    // it falls back to local verification on this isolate.
    expect(await pool.verify(e.pubkey, e.id, e.sig), SignatureResult.valid);
    expect(
      await pool.verify(e.pubkey, e.id, '00' * 64),
      SignatureResult.invalid,
    );
  });

  test('relay: order, duplicate, replaceable and deletion with pool', () async {
    final dir = await Directory.systemTemp.createTemp('relay_pool');
    final storage = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(storage, wsWorkers: 1, verificationWorkers: 3);
    await relay.listen(port: 0);
    addTearDown(() async {
      await relay.stop();
      storage.close();
      await dir.delete(recursive: true);
    });
    final c = WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final keys = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Burst without waiting for OKs: note, its duplicate, bad
    // signature, profile v1 and v2 (replaceable) and deletion
    // of the note. If processing jumped the arrival order, the
    // duplicate could win, v1 overwrite v2, or the deletion
    // arrive before the note and resurrect it.
    final note = _note(keys, 'a borrar', created: now);
    final profileV1 = Event.create(
      keys,
      kind: 0,
      content: '{"name":"v1"}',
      createdAt: now,
    );
    final profileV2 = Event.create(
      keys,
      kind: 0,
      content: '{"name":"v2"}',
      createdAt: now + 10,
    );
    final deletion = Event.create(
      keys,
      kind: 5,
      content: '',
      tags: [
        ['e', note.id],
      ],
      createdAt: now + 20,
    );
    for (final e in [
      note,
      note,
      _badSig(_note(keys, 'mala')),
      profileV1,
      profileV2,
      deletion,
    ]) {
      c.send(['EVENT', e.toJson()]);
    }
    final oks = [for (var i = 0; i < 6; i++) await c.next()];
    // OKs in arrival order, each with its own result.
    expect(oks.map((o) => o[2]), [true, true, false, true, true, true]);
    expect(oks[1][3], contains('duplicate'));
    expect(oks[2][3], contains('firma Schnorr'));

    // Final state: note deleted, profile v2.
    final notes = await reqUntilEose(c, 'notes', {
      'kinds': [1],
    });
    expect(notes.events, isEmpty);
    final profile = await reqUntilEose(c, 'profile', {
      'kinds': [0],
    });
    expect(profile.events.single['content'], '{"name":"v2"}');
    await c.ws.close();
  });

  test('relay with pool disabled still verifies', () async {
    final dir = await Directory.systemTemp.createTemp('relay_no_pool');
    final storage = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(storage, wsWorkers: 1, verificationWorkers: 0);
    await relay.listen(port: 0);
    addTearDown(() async {
      await relay.stop();
      storage.close();
      await dir.delete(recursive: true);
    });
    final c = WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final keys = NostrKeys.generate();
    expect((await publish(c, _note(keys, 'sin pool')))[2], isTrue);
    expect((await publish(c, _badSig(_note(keys, 'mala'))))[2], isFalse);
    await c.ws.close();
  });

  test(
    'exact duplicate skips the pool; different signature verifies',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_dup');
      final storage = SqliteStore.open('${dir.path}/relay.db');
      // 1 worker and queue 0: with the only verifier busy, an
      // EVENT needing a signature is rejected rate-limited.
      final relay = RelayNostr(
        storage,
        wsWorkers: 1,
        verificationWorkers: 1,
        verificationQueueCap: 0,
      );
      await relay.listen(port: 0);
      addTearDown(() async {
        await relay.stop();
        storage.close();
        await dir.delete(recursive: true);
      });
      final c = WsClient(
        await WebSocket.connect('ws://127.0.0.1:${relay.port}'),
      );
      final keys = NostrKeys.generate();
      final note = _note(keys, 'ya guardada');
      expect((await publish(c, note))[2], isTrue);
      expect(storage.alreadyStoredWithSignature(note.id, note.sig), isTrue);
      expect(storage.alreadyStoredWithSignature(note.id, '00' * 64), isFalse);

      // Burst: new event (takes the verifier) and behind it the
      // exact duplicate. The duplicate needs no signature — it
      // already verified when stored — so it joins the chain
      // and answers duplicate in order, no rate-limited.
      c.send(['EVENT', _note(keys, 'nueva').toJson()]);
      c.send(['EVENT', note.toJson()]);
      final okNew = await c.next();
      final okDup = await c.next();
      expect(okNew[2], isTrue);
      expect(okDup[2], isTrue);
      expect(okDup[3], contains('duplicate'));

      // The same id with another signature does not take the
      // shortcut: it is verified and rejected.
      final okBad = await publish(c, _badSig(note));
      expect(okBad[2], isFalse);
      expect(okBad[3], contains('firma Schnorr'));
      await c.ws.close();
    },
  );

  test(
    'NIP-86 RPC verifies in the pool: full queue gives 429, no block',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_rpc_pool');
      final storage = SqliteStore.open('${dir.path}/relay.db');
      final admin = NostrKeys.generate();
      // 1 worker and queue 63: total capacity 64 jobs.
      final relay = RelayNostr(
        storage,
        wsWorkers: 1,
        admins: {admin.publicKey},
        verificationWorkers: 1,
        verificationQueueCap: 63,
      );
      await relay.listen(port: 0);
      addTearDown(() async {
        await relay.stop();
        storage.close();
        await dir.delete(recursive: true);
      });

      // Token and client built once: signing and connecting
      // after filling the queue took longer than the drain.
      const body = '{"method":"supportedmethods","params":[]}';
      final token = Event.create(
        admin,
        kind: 27235,
        content: '',
        tags: [
          ['u', 'ws://127.0.0.1:${relay.port}'],
          ['method', 'POST'],
          ['payload', sha256.convert(utf8.encode(body)).toString()],
        ],
      );
      final authorization =
          'Nostr ${base64Encode(utf8.encode(jsonEncode(token.toJson())))}';
      final client = HttpClient();
      addTearDown(client.close);

      Future<HttpClientRequest> prepareRpc() async {
        final req = await client.postUrl(
          Uri.parse('http://127.0.0.1:${relay.port}/'),
        );
        req.headers.contentType = ContentType('application', 'nostr+json+rpc');
        req.headers.set('authorization', authorization);
        req.write(body);
        return req;
      }

      Future<int> rpc() async {
        final resp = await (await prepareRpc()).close();
        await resp.drain<void>();
        return resp.statusCode;
      }

      // Valid admin token: gets in, verifying in the pool.
      expect(await rpc(), 200);

      // Request already written and not closed: the relay waits
      // for the full body. Only then is the queue filled (64
      // jobs at once on the only verifier) and the request
      // closed, so the 429 does not depend on signing/connect
      // time. DISTINCT occupants signed beforehand: repeating
      // the same event hits the verified-signature cache and
      // the queue drains instantly (on Windows the RPC arrived
      // with the queue already empty and got 200 instead of
      // 429). Each distinct signature costs real Schnorr on
      // the only worker, so the queue is still full when the
      // RPC comes in.
      final notes = [for (var i = 0; i < 64; i++) _note(admin, 'ocupante-$i')];
      final saturatedReq = await prepareRpc();
      final occupants = [
        for (final note in notes)
          relay.session.verificationPool.verify(
            note.pubkey,
            note.id,
            note.sig,
          )!,
      ];
      final saturatedResp = await saturatedReq.close();
      await saturatedResp.drain<void>();
      expect(saturatedResp.statusCode, 429);
      expect(await Future.wait(occupants), everyElement(SignatureResult.valid));

      // Once a slot frees up, the same RPC gets in again.
      expect(await rpc(), 200);
    },
  );
}
