// NIP-86: HTTP JSON-RPC with admin NIP-98; 401 without admin,
// banpubkey/banevent/kinds/blockip/changerelayname/claims/roles.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-86 management with admin NIP-98', () async {
    final admin = NostrKeys.generate();
    final t = await start(admins: {admin.publicKey});
    final me = NostrKeys.generate();
    final cli = await t.connect();

    Future<({int state, Map<String, dynamic> body})> rpc(
      String method,
      List<dynamic> params, {
      NostrKeys? who,
    }) async {
      final body = jsonEncode({'method': method, 'params': params});
      final client = HttpClient();
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:${t.port}/'),
      );
      req.headers.contentType = ContentType('application', 'nostr+json+rpc');
      if (who != null) {
        final auth = Event.create(
          who,
          kind: 27235,
          content: '',
          tags: [
            ['u', 'ws://127.0.0.1:${t.port}'],
            ['method', 'POST'],
            ['payload', sha256.convert(utf8.encode(body)).toString()],
          ],
        );
        req.headers.set(
          'authorization',
          'Nostr ${base64Encode(utf8.encode(jsonEncode(auth.toJson())))}',
        );
      }
      req.write(body);
      final resp = await req.close();
      final text = await resp.transform(utf8.decoder).join();
      client.close();
      return (
        state: resp.statusCode,
        body: jsonDecode(text) as Map<String, dynamic>,
      );
    }

    expect((await rpc('supportedmethods', [])).state, 401);
    expect((await rpc('supportedmethods', [], who: me)).state, 401);
    var r = await rpc('supportedmethods', [], who: admin);
    expect(r.state, 200);
    expect(r.body['result'], contains('banpubkey'));
    expect((r.body['result'] as List).length, 32);

    // banpubkey blocks publishing; unban frees it.
    await rpc('banpubkey', [me.publicKey, 'spam'], who: admin);
    r = await rpc('listbannedpubkeys', [], who: admin);
    expect((r.body['result'] as List).single['pubkey'], me.publicKey);
    var ok = await publish(cli, Event.create(me, kind: 1, content: 'x'));
    expect(ok[2], isFalse);
    await rpc('unbanpubkey', [me.publicKey], who: admin);
    final note = Event.create(me, kind: 1, content: 'hola');
    expect((await publish(cli, note))[2], isTrue);

    // banevent deletes the event.
    await rpc('banevent', [note.id, 'malo'], who: admin);
    var request = await reqUntilEose(cli, 'a', {
      'kinds': [1],
    });
    expect(request.events, isEmpty);
    r = await rpc('listbannedevents', [], who: admin);
    expect((r.body['result'] as List).single['id'], note.id);

    // disallowkind / allowkind.
    await rpc('disallowkind', [1], who: admin);
    ok = await publish(cli, Event.create(me, kind: 1, content: 'y'));
    expect(ok[2], isFalse);
    r = await rpc('listdisallowedkinds', [], who: admin);
    expect(r.body['result'], [1]);
    await rpc('allowkind', [1], who: admin);
    expect(
      (await publish(cli, Event.create(me, kind: 1, content: 'z')))[2],
      isTrue,
    );

    // changerelayname shows in NIP-11.
    await rpc('changerelayname', ['mi relay'], who: admin);
    expect((await t.info11())['name'], 'mi relay');

    // createclaim usable in NIP-43 join.
    await rpc('createclaim', ['codigo-secreto'], who: admin);
    r = await rpc('listclaims', [], who: admin);
    expect(r.body['result'], contains('codigo-secreto'));
    await authenticate(cli, me);
    ok = await publish(
      cli,
      Event.create(
        me,
        kind: 28934,
        content: '',
        tags: [
          ['-'],
          ['claim', 'codigo-secreto'],
        ],
      ),
    );
    expect(ok[2], isTrue, reason: '$ok');

    // Roles: creating publishes 33534, assigning shows in 13534.
    await rpc('createrole', ['mod', 'Moderador', 'cuida', 255, 1], who: admin);
    request = await reqUntilEose(cli, 'rol', {
      'kinds': [33534],
    });
    expect(request.events.single['pubkey'], t.identity.publicKey);
    await rpc('assignrole', [me.publicKey, 'mod'], who: admin);
    request = await reqUntilEose(cli, 'lista', {
      'kinds': [13534],
    });
    final members = (request.events.single['tags'] as List).cast<List>();
    expect(
      members.any(
        (x) => x[0] == 'member' && x[1] == me.publicKey && x[2] == 'mod',
      ),
      isTrue,
    );
    r = await rpc('listeventsneedingmoderation', [], who: admin);
    expect(r.body['result'], isEmpty);

    // allowpubkey: with allowlist only whoever is in publishes; without
    // allowlist (empty) anyone publishes again. The handler
    // checks existence LIMIT 1, does not load the list per event
    // (banco/bench_allowlist.py).
    await rpc('allowpubkey', [admin.publicKey], who: admin);
    ok = await publish(cli, Event.create(me, kind: 1, content: 'fuera'));
    expect(ok[2], isFalse);
    await rpc('allowpubkey', [me.publicKey], who: admin);
    expect(
      (await publish(cli, Event.create(me, kind: 1, content: 'dentro')))[2],
      isTrue,
    );
    await rpc('unallowpubkey', [admin.publicKey], who: admin);
    await rpc('unallowpubkey', [me.publicKey], who: admin);
    expect(
      (await publish(cli, Event.create(me, kind: 1, content: 'libre')))[2],
      isTrue,
    );

    // blockip: 127.0.0.1 blocked -> HTTP 403 (at the end, cuts everything).
    await rpc('blockip', ['127.0.0.1', 'prueba'], who: admin);
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:${t.port}/'));
    final resp = await req.close();
    expect(resp.statusCode, 403);
    client.close();
    await t.close();
  });
}
