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

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip55.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  final clavesAna = ClavesNostr.generar();
  final ana = FirmanteAndroidLocal(clavesAna, package: 'com.example.signer');
  final beto = FirmanteAndroidLocal(ClavesNostr.generar(),
      package: 'com.example.signer');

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
      PermisoNip55(MetodoNip55.signEvent, kind: 22242),
      PermisoNip55(MetodoNip55.nip44Decrypt),
    ];
    expect([
      for (final p in permisos) p.aJson()
    ], [
      {'type': 'sign_event', 'kind': 22242},
      {'type': 'nip44_decrypt'},
    ]);
    expect(PermisoNip55.desdeJson({'type': 'sign_event', 'kind': 22242}),
        permisos.first);
    expect(() => PermisoNip55(MetodoNip55.nip44Decrypt, kind: 1),
        throwsArgumentError);

    final conexion = ana.atender(SolicitudNip55(
        metodo: MetodoNip55.getPublicKey, permissions: permisos));
    expect(conexion.result, clavesAna.publica);
    expect(conexion.result, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(conexion.package, 'com.example.signer');
    expect(conexion.rejected, isFalse);

    final firma = ana.atender(SolicitudNip55(
      metodo: MetodoNip55.signEvent,
      payload: eventoJson(1, 'firmado por el firmante'),
      currentUser: ana.userPubkey,
      id: 'pedido-1',
    ));
    expect(firma.id, 'pedido-1');
    expect(firma.result, matches(RegExp(r'^[0-9a-f]{128}$')));
    final firmado = Evento.desdeJson(jsonDecode(firma.event!))!;
    expect(firmado.pubkey, ana.userPubkey);
    expect(firmado.sig, firma.result);
    expect(firmado.validar(), isNull);

    final cifrado = ana.atender(SolicitudNip55(
        metodo: MetodoNip55.nip44Encrypt,
        payload: 'secreto del firmante',
        pubkey: beto.userPubkey,
        currentUser: ana.userPubkey));
    expect(cifrado.result, isNot(contains('secreto')));
    final claro = beto.atender(SolicitudNip55(
        metodo: MetodoNip55.nip44Decrypt,
        payload: cifrado.result!,
        pubkey: ana.userPubkey,
        currentUser: beto.userPubkey));
    expect(claro.result, 'secreto del firmante');

    // nip04 no se finge y el zap con anon tampoco; el zap
    // público sin anon vuelve tal cual.
    expect(
        () => ana.atender(SolicitudNip55(
            metodo: MetodoNip55.nip04Encrypt,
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
            .atender(SolicitudNip55(
                metodo: MetodoNip55.decryptZapEvent, payload: zapPublico))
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
        () => ana.atender(SolicitudNip55(
            metodo: MetodoNip55.decryptZapEvent, payload: zapAnon)),
        throwsUnsupportedError);
  });

  test('rechazo, fallo y validación de la solicitud', () {
    final pedido = SolicitudNip55(
        metodo: MetodoNip55.signEvent,
        payload: eventoJson(1, 'no'),
        id: 'pedido-2');
    final rechazado = ana.atender(pedido, aprobado: false);
    expect(rechazado.rejected, isTrue);
    expect(rechazado.result, isNull);
    // current_user ajeno: ese usuario no está en el firmante.
    expect(
        ana
            .atender(SolicitudNip55(
                metodo: MetodoNip55.signEvent,
                payload: eventoJson(1, 'ajeno'),
                currentUser: beto.userPubkey))
            .rejected,
        isTrue);

    // Intent de vuelta: RESULT_OK + rejected es rechazo;
    // otro resultCode es fallo del firmante, no rechazo.
    final desdeIntent = ResultadoNip55.desdeIntent(
        ResultadoNip55.resultOk, rechazado.aExtras());
    expect(desdeIntent.rejected, isTrue);
    expect(desdeIntent.id, 'pedido-2');
    expect(() => ResultadoNip55.desdeIntent(0, const {}), throwsStateError);

    // Solicitudes fuera de la tabla de métodos no se atienden.
    expect(
        () =>
            SolicitudNip55(metodo: MetodoNip55.getPublicKey, payload: 'sobra'),
        throwsArgumentError);
    expect(
        () => SolicitudNip55(
            metodo: MetodoNip55.nip44Encrypt, payload: 'sin pubkey'),
        throwsArgumentError);
    expect(
        () => SolicitudNip55(metodo: MetodoNip55.signEvent, payload: 'no-json'),
        throwsFormatException);
    expect(
        () => SolicitudNip55(
            metodo: MetodoNip55.signEvent,
            payload: eventoJson(65536, 'kind fuera')),
        throwsArgumentError);
    expect(() => MetodoNip55.desdeNombre('borrar_todo'), throwsFormatException);
  });

  test('transportes: intent, content resolver, web y gzip', () {
    final pedido = SolicitudNip55(
      metodo: MetodoNip55.signEvent,
      payload: eventoJson(22242, ''),
      currentUser: ana.userPubkey,
      id: 'auth-1',
    );
    final intent = intentNip55(pedido, package: 'com.example.signer');
    expect(intent.uri, 'nostrsigner:${pedido.payload}');
    expect(intent.package, 'com.example.signer');
    expect(intent.extras, {
      'type': 'sign_event',
      'id': 'auth-1',
      'current_user': ana.userPubkey,
    });
    // Sin package solo get_public_key (aún no se conoce).
    expect(
        intentNip55(SolicitudNip55(metodo: MetodoNip55.getPublicKey)).package,
        isNull);
    expect(() => intentNip55(pedido), throwsArgumentError);

    final cr = contentResolverNip55(pedido, 'com.example.signer');
    expect(cr.uri, 'content://com.example.signer.SIGN_EVENT');
    expect(cr.selectionArgs, [pedido.payload, '', ana.userPubkey]);

    // Content Resolver: sin permiso recordado null (caer al
    // Intent); con permiso por kind responde solo ese kind;
    // con rechazo recordado columna rejected (no caer).
    expect(ana.atenderContentResolver(pedido), isNull);
    ana.permisosRecordados
        .add(PermisoNip55(MetodoNip55.signEvent, kind: 22242));
    final columnas = ana.atenderContentResolver(pedido)!;
    expect(columnas['result'], matches(RegExp(r'^[0-9a-f]{128}$')));
    expect(columnas['event'], isNotNull);
    final otroKind = SolicitudNip55(
        metodo: MetodoNip55.signEvent,
        payload: eventoJson(1, 'otro kind'),
        currentUser: ana.userPubkey);
    expect(ana.atenderContentResolver(otroKind), isNull);
    ana.rechazosRecordados.add(PermisoNip55(MetodoNip55.signEvent));
    expect(ana.atenderContentResolver(otroKind), {'rejected': 'true'});
    ana.rechazosRecordados.clear();
    ana.permisosRecordados.clear();

    // Web: URL con callbackUrl de ejemplo.com y vuelta.
    final url = urlWebNip55(
      SolicitudNip55(
          metodo: MetodoNip55.signEvent,
          payload: eventoJson(1, 'desde la web')),
      callbackUrl: 'https://example.com/?event=',
      returnType: 'signature',
    );
    expect(url, startsWith('nostrsigner:%7B'));
    expect(url, contains('type=sign_event'));
    final vuelta = parsearUrlWebNip55(url);
    expect(vuelta.solicitud.metodo, MetodoNip55.signEvent);
    expect(vuelta.solicitud.kindEvento, 1);
    expect(vuelta.callbackUrl, 'https://example.com/?event=');
    expect(vuelta.returnType, 'signature');
    expect(vuelta.compressionType, 'none');
    expect(() => parsearUrlWebNip55('https://example.com/'),
        throwsFormatException);

    // gzip Signer1 ida y vuelta; sin prefijo no se acepta.
    final comprimido = comprimirEventoNip55(pedido.payload);
    expect(comprimido, startsWith('Signer1'));
    expect(descomprimirEventoNip55(comprimido), pedido.payload);
    expect(
        () => descomprimirEventoNip55(pedido.payload), throwsFormatException);

    // results de varios sign_event en un solo extra.
    final varios = codificarResultadosNip55([
      ResultadoNip55(package: 'com.example.signer', result: 'aa', id: '1'),
      ResultadoNip55(package: 'com.example.signer', result: 'bb', id: '2'),
    ]);
    final leidos = decodificarResultadosNip55(varios);
    expect([for (final r in leidos) r.id], ['1', '2']);
    expect(leidos.first.result, 'aa');
  });

  test('por WebSocket: firmado por el firmante entra y se sirve', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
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
    final firma = ana.atender(SolicitudNip55(
      metodo: MetodoNip55.signEvent,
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
    final nota = Evento.desdeJson(jsonDecode(firma.event!))!;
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
