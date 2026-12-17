/// NIP-55: firmante Android de cliente. get_public_key con
/// permissions, sign_event (result=firma + event firmado),
/// nip44 ida y vuelta entre firmantes, nip04 y zap con anon
/// sin fingir (UnsupportedError), rechazo del usuario distinto
/// de fallo del firmante, Content Resolver solo con permiso
/// recordado (null = caer al Intent, columna rejected = no
/// caer), URL web con callbackUrl y gzip Signer1. Por
/// WebSocket: la nota firmada por el firmante entra, se
/// difunde y se baja por REQ; el relay nunca ve la privada.
/// NIP-11 declara 55.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip55.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  final clavesAna = NostrKeys.generate();
  final ana = LocalAndroidSigner(clavesAna, package: 'com.example.signer');
  final beto =
      LocalAndroidSigner(NostrKeys.generate(), package: 'com.example.signer');

  String eventoJson(int kind, String content) => jsonEncode({
        'created_at': 1700000000,
        'kind': kind,
        'tags': [
          ['t', 'nip55']
        ],
        'content': content,
      });

  test('get_public_key, sign_event y nip44 entre firmantes', () {
    final permisos = [
      Nip55Permission(Nip55Method.signEvent, kind: 22242),
      Nip55Permission(Nip55Method.nip44Decrypt),
    ];
    expect([
      for (final p in permisos) p.toJson()
    ], [
      {'type': 'sign_event', 'kind': 22242},
      {'type': 'nip44_decrypt'},
    ]);
    expect(Nip55Permission.fromJson({'type': 'sign_event', 'kind': 22242}),
        permisos.first);
    expect(() => Nip55Permission(Nip55Method.nip44Decrypt, kind: 1),
        throwsArgumentError);

    final conexion = ana.serve(
        Nip55Request(method: Nip55Method.getPublicKey, permissions: permisos));
    expect(conexion.result, clavesAna.publicKey);
    expect(conexion.result, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(conexion.package, 'com.example.signer');
    expect(conexion.rejected, isFalse);

    final firma = ana.serve(Nip55Request(
      method: Nip55Method.signEvent,
      payload: eventoJson(1, 'firmado por el firmante'),
      currentUser: ana.userPubkey,
      id: 'pedido-1',
    ));
    expect(firma.id, 'pedido-1');
    expect(firma.result, matches(RegExp(r'^[0-9a-f]{128}$')));
    final firmado = Event.fromJson(jsonDecode(firma.event!))!;
    expect(firmado.pubkey, ana.userPubkey);
    expect(firmado.sig, firma.result);
    expect(firmado.validate(), isNull);

    final cifrado = ana.serve(Nip55Request(
        method: Nip55Method.nip44Encrypt,
        payload: 'secreto del firmante',
        pubkey: beto.userPubkey,
        currentUser: ana.userPubkey));
    expect(cifrado.result, isNot(contains('secreto')));
    final claro = beto.serve(Nip55Request(
        method: Nip55Method.nip44Decrypt,
        payload: cifrado.result!,
        pubkey: ana.userPubkey,
        currentUser: beto.userPubkey));
    expect(claro.result, 'secreto del firmante');

    // nip04 no se finge y el zap con anon tampoco; el zap
    // público sin anon vuelve tal cual.
    expect(
        () => ana.serve(Nip55Request(
            method: Nip55Method.nip04Encrypt,
            payload: 'x',
            pubkey: beto.userPubkey)),
        throwsUnsupportedError);
    final zapPublico = jsonEncode({
      'kind': 9735,
      'tags': [
        ['p', ana.userPubkey]
      ],
      'content': '',
    });
    expect(
        ana
            .serve(Nip55Request(
                method: Nip55Method.decryptZapEvent, payload: zapPublico))
            .result,
        zapPublico);
    final zapAnon = jsonEncode({
      'kind': 9735,
      'tags': [
        ['anon', 'cifrado']
      ],
      'content': '',
    });
    expect(
        () => ana.serve(Nip55Request(
            method: Nip55Method.decryptZapEvent, payload: zapAnon)),
        throwsUnsupportedError);
  });

  test('rechazo, fallo y validación de la solicitud', () {
    final pedido = Nip55Request(
        method: Nip55Method.signEvent,
        payload: eventoJson(1, 'no'),
        id: 'pedido-2');
    final rechazado = ana.serve(pedido, approved: false);
    expect(rechazado.rejected, isTrue);
    expect(rechazado.result, isNull);
    // current_user ajeno: ese usuario no está en el firmante.
    expect(
        ana
            .serve(Nip55Request(
                method: Nip55Method.signEvent,
                payload: eventoJson(1, 'ajeno'),
                currentUser: beto.userPubkey))
            .rejected,
        isTrue);

    // Intent de vuelta: RESULT_OK + rejected es rechazo;
    // otro resultCode es fallo del firmante, no rechazo.
    final fromIntent =
        Nip55Result.fromIntent(Nip55Result.resultOk, rechazado.toExtras());
    expect(fromIntent.rejected, isTrue);
    expect(fromIntent.id, 'pedido-2');
    expect(() => Nip55Result.fromIntent(0, const {}), throwsStateError);

    // Solicitudes fuera de la tabla de métodos no se atienden.
    expect(
        () => Nip55Request(method: Nip55Method.getPublicKey, payload: 'sobra'),
        throwsArgumentError);
    expect(
        () => Nip55Request(
            method: Nip55Method.nip44Encrypt, payload: 'sin pubkey'),
        throwsArgumentError);
    expect(
        () => Nip55Request(method: Nip55Method.signEvent, payload: 'no-json'),
        throwsFormatException);
    expect(
        () => Nip55Request(
            method: Nip55Method.signEvent,
            payload: eventoJson(65536, 'kind fuera')),
        throwsArgumentError);
    expect(() => Nip55Method.fromName('borrar_todo'), throwsFormatException);
  });

  test('transportes: intent, content resolver, web y gzip', () {
    final pedido = Nip55Request(
      method: Nip55Method.signEvent,
      payload: eventoJson(22242, ''),
      currentUser: ana.userPubkey,
      id: 'auth-1',
    );
    final intent = nip55Intent(pedido, package: 'com.example.signer');
    expect(intent.uri, 'nostrsigner:${pedido.payload}');
    expect(intent.package, 'com.example.signer');
    expect(intent.extras, {
      'type': 'sign_event',
      'id': 'auth-1',
      'current_user': ana.userPubkey,
    });
    // Sin package solo get_public_key (aún no se conoce).
    expect(nip55Intent(Nip55Request(method: Nip55Method.getPublicKey)).package,
        isNull);
    expect(() => nip55Intent(pedido), throwsArgumentError);

    final cr = nip55ContentResolver(pedido, 'com.example.signer');
    expect(cr.uri, 'content://com.example.signer.SIGN_EVENT');
    expect(cr.selectionArgs, [pedido.payload, '', ana.userPubkey]);

    // Content Resolver: sin permiso recordado null (caer al
    // Intent); con permiso por kind responde solo ese kind;
    // con rechazo recordado columna rejected (no caer).
    expect(ana.serveContentResolver(pedido), isNull);
    ana.rememberedPermissions
        .add(Nip55Permission(Nip55Method.signEvent, kind: 22242));
    final columnas = ana.serveContentResolver(pedido)!;
    expect(columnas['result'], matches(RegExp(r'^[0-9a-f]{128}$')));
    expect(columnas['event'], isNotNull);
    final otroKind = Nip55Request(
        method: Nip55Method.signEvent,
        payload: eventoJson(1, 'otro kind'),
        currentUser: ana.userPubkey);
    expect(ana.serveContentResolver(otroKind), isNull);
    ana.rememberedRejections.add(Nip55Permission(Nip55Method.signEvent));
    expect(ana.serveContentResolver(otroKind), {'rejected': 'true'});
    ana.rememberedRejections.clear();
    ana.rememberedPermissions.clear();

    // Web: URL con callbackUrl de ejemplo.com y vuelta.
    final url = nip55WebUrl(
      Nip55Request(
          method: Nip55Method.signEvent,
          payload: eventoJson(1, 'desde la web')),
      callbackUrl: 'https://example.com/?event=',
      returnType: 'signature',
    );
    expect(url, startsWith('nostrsigner:%7B'));
    expect(url, contains('type=sign_event'));
    final vuelta = parseNip55WebUrl(url);
    expect(vuelta.request.method, Nip55Method.signEvent);
    expect(vuelta.request.eventKind, 1);
    expect(vuelta.callbackUrl, 'https://example.com/?event=');
    expect(vuelta.returnType, 'signature');
    expect(vuelta.compressionType, 'none');
    expect(
        () => parseNip55WebUrl('https://example.com/'), throwsFormatException);

    // gzip Signer1 ida y vuelta; sin prefijo no se acepta.
    final comprimido = compressNip55Event(pedido.payload);
    expect(comprimido, startsWith('Signer1'));
    expect(decompressNip55Event(comprimido), pedido.payload);
    expect(() => decompressNip55Event(pedido.payload), throwsFormatException);

    // results de varios sign_event en un solo extra.
    final varios = encodeNip55Results([
      Nip55Result(package: 'com.example.signer', result: 'aa', id: '1'),
      Nip55Result(package: 'com.example.signer', result: 'bb', id: '2'),
    ]);
    final leidos = decodeNip55Results(varios);
    expect([for (final r in leidos) r.id], ['1', '2']);
    expect(leidos.first.result, 'aa');
  });

  test('por WebSocket: firmado por el firmante entra y se sirve', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final autor = await rt.conectar();
    final lector = await rt.conectar();
    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final firma = ana.serve(Nip55Request(
      method: Nip55Method.signEvent,
      payload: jsonEncode({
        'created_at': ahora,
        'kind': 1,
        'tags': [
          ['t', 'nip55']
        ],
        'content': 'firmado sin mostrar la privada',
      }),
      currentUser: ana.userPubkey,
    ));
    final nota = Event.fromJson(jsonDecode(firma.event!))!;
    final ok = await publicar(autor, nota);
    expect(ok[2], isTrue, reason: '$ok');
    final enVivo = await lector.siguiente();
    expect(enVivo[0], 'EVENT');
    expect((enVivo[2] as Map)['id'], nota.id);
    expect((enVivo[2] as Map)['pubkey'], ana.userPubkey);

    final bajadas = await pedir(lector, 'bajada', {
      'authors': [ana.userPubkey],
      '#t': ['nip55'],
    });
    expect([for (final e in bajadas.eventos) e['id']], [nota.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(55));
  });
}
