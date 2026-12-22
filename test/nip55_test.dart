// NIP-55: Android client signer. get_public_key with
// permissions, sign_event (result=signature + signed event),
// nip44 round trip between signers, nip04 and zap with anon
// without faking (UnsupportedError), user rejection distinct
// from signer failure, Content Resolver only with remembered
// permission (null = fall to the Intent, rejected column = do not
// fall), web URL with callbackUrl and gzip Signer1. Over
// WebSocket: the note signed by the signer gets in, is
// broadcast and downloaded by REQ; the relay never sees the private key.
// NIP-11 declares 55.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip55.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  final keysAna = NostrKeys.generate();
  final ana = LocalAndroidSigner(keysAna, package: 'com.example.signer');
  final beto = LocalAndroidSigner(
    NostrKeys.generate(),
    package: 'com.example.signer',
  );

  String eventJson(int kind, String content) => jsonEncode({
    'created_at': 1700000000,
    'kind': kind,
    'tags': [
      ['t', 'nip55'],
    ],
    'content': content,
  });

  test('get_public_key, sign_event and nip44 between signers', () {
    final permissions = [
      Nip55Permission(Nip55Method.signEvent, kind: 22242),
      Nip55Permission(Nip55Method.nip44Decrypt),
    ];
    expect(
      [for (final p in permissions) p.toJson()],
      [
        {'type': 'sign_event', 'kind': 22242},
        {'type': 'nip44_decrypt'},
      ],
    );
    expect(
      Nip55Permission.fromJson({'type': 'sign_event', 'kind': 22242}),
      permissions.first,
    );
    expect(
      () => Nip55Permission(Nip55Method.nip44Decrypt, kind: 1),
      throwsArgumentError,
    );

    final connection = ana.serve(
      Nip55Request(method: Nip55Method.getPublicKey, permissions: permissions),
    );
    expect(connection.result, keysAna.publicKey);
    expect(connection.result, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(connection.package, 'com.example.signer');
    expect(connection.rejected, isFalse);

    final signature = ana.serve(
      Nip55Request(
        method: Nip55Method.signEvent,
        payload: eventJson(1, 'firmado por el firmante'),
        currentUser: ana.userPubkey,
        id: 'pedido-1',
      ),
    );
    expect(signature.id, 'pedido-1');
    expect(signature.result, matches(RegExp(r'^[0-9a-f]{128}$')));
    final signed = Event.fromJson(jsonDecode(signature.event!))!;
    expect(signed.pubkey, ana.userPubkey);
    expect(signed.sig, signature.result);
    expect(signed.validate(), isNull);

    final encrypted = ana.serve(
      Nip55Request(
        method: Nip55Method.nip44Encrypt,
        payload: 'secreto del firmante',
        pubkey: beto.userPubkey,
        currentUser: ana.userPubkey,
      ),
    );
    expect(encrypted.result, isNot(contains('secreto')));
    final clear = beto.serve(
      Nip55Request(
        method: Nip55Method.nip44Decrypt,
        payload: encrypted.result!,
        pubkey: ana.userPubkey,
        currentUser: beto.userPubkey,
      ),
    );
    expect(clear.result, 'secreto del firmante');

    // nip04 is not faked and neither is zap with anon; public
    // zap without anon comes back as is.
    expect(
      () => ana.serve(
        Nip55Request(
          method: Nip55Method.nip04Encrypt,
          payload: 'x',
          pubkey: beto.userPubkey,
        ),
      ),
      throwsUnsupportedError,
    );
    final zapPublic = jsonEncode({
      'kind': 9735,
      'tags': [
        ['p', ana.userPubkey],
      ],
      'content': '',
    });
    expect(
      ana
          .serve(
            Nip55Request(
              method: Nip55Method.decryptZapEvent,
              payload: zapPublic,
            ),
          )
          .result,
      zapPublic,
    );
    final zapAnon = jsonEncode({
      'kind': 9735,
      'tags': [
        ['anon', 'cifrado'],
      ],
      'content': '',
    });
    expect(
      () => ana.serve(
        Nip55Request(method: Nip55Method.decryptZapEvent, payload: zapAnon),
      ),
      throwsUnsupportedError,
    );
  });

  test('rejection, failure and request validation', () {
    final request = Nip55Request(
      method: Nip55Method.signEvent,
      payload: eventJson(1, 'no'),
      id: 'pedido-2',
    );
    final rejected = ana.serve(request, approved: false);
    expect(rejected.rejected, isTrue);
    expect(rejected.result, isNull);
    // Foreign current_user: that user is not in the signer.
    expect(
      ana
          .serve(
            Nip55Request(
              method: Nip55Method.signEvent,
              payload: eventJson(1, 'ajeno'),
              currentUser: beto.userPubkey,
            ),
          )
          .rejected,
      isTrue,
    );

    // Return Intent: RESULT_OK + rejected is rejection;
    // another resultCode is signer failure, not rejection.
    final fromIntent = Nip55Result.fromIntent(
      Nip55Result.resultOk,
      rejected.toExtras(),
    );
    expect(fromIntent.rejected, isTrue);
    expect(fromIntent.id, 'pedido-2');
    expect(() => Nip55Result.fromIntent(0, const {}), throwsStateError);

    // Requests outside the method table are not served.
    expect(
      () => Nip55Request(method: Nip55Method.getPublicKey, payload: 'sobra'),
      throwsArgumentError,
    );
    expect(
      () =>
          Nip55Request(method: Nip55Method.nip44Encrypt, payload: 'sin pubkey'),
      throwsArgumentError,
    );
    expect(
      () => Nip55Request(method: Nip55Method.signEvent, payload: 'no-json'),
      throwsFormatException,
    );
    expect(
      () => Nip55Request(
        method: Nip55Method.signEvent,
        payload: eventJson(65536, 'kind fuera'),
      ),
      throwsArgumentError,
    );
    expect(() => Nip55Method.fromName('borrar_todo'), throwsFormatException);
  });

  test('transports: intent, content resolver, web and gzip', () {
    final request = Nip55Request(
      method: Nip55Method.signEvent,
      payload: eventJson(22242, ''),
      currentUser: ana.userPubkey,
      id: 'auth-1',
    );
    final intent = nip55Intent(request, package: 'com.example.signer');
    expect(intent.uri, 'nostrsigner:${request.payload}');
    expect(intent.package, 'com.example.signer');
    expect(intent.extras, {
      'type': 'sign_event',
      'id': 'auth-1',
      'current_user': ana.userPubkey,
    });
    // Without package only get_public_key (not known yet).
    expect(
      nip55Intent(Nip55Request(method: Nip55Method.getPublicKey)).package,
      isNull,
    );
    expect(() => nip55Intent(request), throwsArgumentError);

    final cr = nip55ContentResolver(request, 'com.example.signer');
    expect(cr.uri, 'content://com.example.signer.SIGN_EVENT');
    expect(cr.selectionArgs, [request.payload, '', ana.userPubkey]);

    // Content Resolver: without remembered permission null (fall to the
    // Intent); with permission per kind answers only that kind;
    // with remembered rejection rejected column (do not fall).
    expect(ana.serveContentResolver(request), isNull);
    ana.rememberedPermissions.add(
      Nip55Permission(Nip55Method.signEvent, kind: 22242),
    );
    final columns = ana.serveContentResolver(request)!;
    expect(columns['result'], matches(RegExp(r'^[0-9a-f]{128}$')));
    expect(columns['event'], isNotNull);
    final otherKind = Nip55Request(
      method: Nip55Method.signEvent,
      payload: eventJson(1, 'otro kind'),
      currentUser: ana.userPubkey,
    );
    expect(ana.serveContentResolver(otherKind), isNull);
    ana.rememberedRejections.add(Nip55Permission(Nip55Method.signEvent));
    expect(ana.serveContentResolver(otherKind), {'rejected': 'true'});
    ana.rememberedRejections.clear();
    ana.rememberedPermissions.clear();

    // Web: URL with ejemplo.com callbackUrl and back.
    final url = nip55WebUrl(
      Nip55Request(
        method: Nip55Method.signEvent,
        payload: eventJson(1, 'desde la web'),
      ),
      callbackUrl: 'https://example.com/?event=',
      returnType: 'signature',
    );
    expect(url, startsWith('nostrsigner:%7B'));
    expect(url, contains('type=sign_event'));
    final lap = parseNip55WebUrl(url);
    expect(lap.request.method, Nip55Method.signEvent);
    expect(lap.request.eventKind, 1);
    expect(lap.callbackUrl, 'https://example.com/?event=');
    expect(lap.returnType, 'signature');
    expect(lap.compressionType, 'none');
    expect(
      () => parseNip55WebUrl('https://example.com/'),
      throwsFormatException,
    );

    // gzip Signer1 round trip; without prefix is not accepted.
    final compressed = compressNip55Event(request.payload);
    expect(compressed, startsWith('Signer1'));
    expect(decompressNip55Event(compressed), request.payload);
    expect(() => decompressNip55Event(request.payload), throwsFormatException);

    // results of several sign_event in a single extra.
    final several = encodeNip55Results([
      Nip55Result(package: 'com.example.signer', result: 'aa', id: '1'),
      Nip55Result(package: 'com.example.signer', result: 'bb', id: '2'),
    ]);
    final read = decodeNip55Results(several);
    expect([for (final r in read) r.id], ['1', '2']);
    expect(read.first.result, 'aa');
  });

  test('over WebSocket: signed by the signer gets in and is served', () async {
    final rt = await start();
    addTearDown(rt.close);
    final author = await rt.connect();
    final reader = await rt.connect();
    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final signature = ana.serve(
      Nip55Request(
        method: Nip55Method.signEvent,
        payload: jsonEncode({
          'created_at': now,
          'kind': 1,
          'tags': [
            ['t', 'nip55'],
          ],
          'content': 'firmado sin mostrar la privada',
        }),
        currentUser: ana.userPubkey,
      ),
    );
    final note = Event.fromJson(jsonDecode(signature.event!))!;
    final ok = await publish(author, note);
    expect(ok[2], isTrue, reason: '$ok');
    final liveReceived = await reader.next();
    expect(liveReceived[0], 'EVENT');
    expect((liveReceived[2] as Map)['id'], note.id);
    expect((liveReceived[2] as Map)['pubkey'], ana.userPubkey);

    final downloads = await reqUntilEose(reader, 'bajada', {
      'authors': [ana.userPubkey],
      '#t': ['nip55'],
    });
    expect([for (final e in downloads.events) e['id']], [note.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(55));
  });
}
