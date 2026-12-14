/// Test NIP-98 autorización HTTP kind 27235, ejercida contra el
/// RPC NIP-86 (único endpoint HTTP autorizado del relay): token
/// válido de admin entra (u ws y http, con query), y se rechaza
/// 401 el token vencido/futuro, de otro método, otra URL/query,
/// payload de otro cuerpo o ausente, content no vacío, tags
/// duplicados, firma rota y firmante no admin. Publicar el 27235
/// por WebSocket se rechaza y no se difunde (no regalar el token).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-98: token HTTP 27235 válido e inválidos', () async {
    final admin = ClavesNostr.generar();
    final t = await levantar(admins: {admin.publica});
    final cli = await t.conectar();
    // Fresco en cada uso: con un `ahora` fijo, el caso futuro
    // (+61 s) deja de ser futuro si el test tarda más de 1 s.
    int ahora() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // POST RPC con el token que se arme; devuelve el estado HTTP.
    Future<int> rpc({
      String ruta = '/',
      String? u,
      String metodo = 'POST',
      String? payload,
      bool sinPayload = false,
      String content = '',
      int? createdAt,
      ClavesNostr? quien,
      List<List<String>>? tagsExtra,
      bool romperFirma = false,
      String cuerpo = '{"method":"supportedmethods","params":[]}',
    }) async {
      final tags = <List<String>>[
        ['u', u ?? 'ws://127.0.0.1:${t.puerto}$ruta'],
        ['method', metodo],
        if (!sinPayload)
          [
            'payload',
            payload ?? sha256.convert(utf8.encode(cuerpo)).toString()
          ],
        ...?tagsExtra,
      ];
      final auth = Evento.crear(quien ?? admin,
          kind: 27235, content: content, tags: tags, createdAt: createdAt);
      final json = auth.aJson();
      if (romperFirma) json['sig'] = '00' * 64;
      final cliente = HttpClient();
      final req =
          await cliente.postUrl(Uri.parse('http://127.0.0.1:${t.puerto}$ruta'));
      req.headers.contentType = ContentType('application', 'nostr+json+rpc');
      req.headers.set('authorization',
          'Nostr ${base64Encode(utf8.encode(jsonEncode(json)))}');
      req.write(cuerpo);
      final resp = await req.close();
      await resp.drain<void>();
      cliente.close();
      return resp.statusCode;
    }

    // Válidos: u como URL ws del relay (como firman los clientes
    // NIP-86), u http exacta, y con query atada al pedido.
    expect(await rpc(), 200);
    expect(await rpc(u: 'http://127.0.0.1:${t.puerto}/'), 200);
    expect(await rpc(ruta: '/?x=1'), 200);

    // Inválidos: todos 401, ninguno ejecuta el RPC.
    final invalidos = <String, Future<int> Function()>{
      'vencido (61 s)': () => rpc(createdAt: ahora() - 61),
      'futuro (61 s)': () => rpc(createdAt: ahora() + 61),
      'método GET': () => rpc(metodo: 'GET'),
      'método minúscula': () => rpc(metodo: 'post'),
      'otra URL': () => rpc(u: 'ws://127.0.0.1:${t.puerto}/otro'),
      'query distinta': () =>
          rpc(ruta: '/?x=1', u: 'ws://127.0.0.1:${t.puerto}/'),
      'otro puerto': () => rpc(u: 'ws://127.0.0.1:9'),
      'payload de otro cuerpo': () =>
          rpc(payload: sha256.convert(utf8.encode('otro')).toString()),
      'payload en mayúsculas': () => rpc(
          payload: sha256
              .convert(utf8.encode('{"method":"supportedmethods","params":[]}'))
              .toString()
              .toUpperCase()),
      'sin payload': () => rpc(sinPayload: true),
      'content no vacío': () => rpc(content: 'hola'),
      'u duplicado': () => rpc(tagsExtra: [
            ['u', 'ws://127.0.0.1:${t.puerto}']
          ]),
      'method duplicado': () => rpc(tagsExtra: [
            ['method', 'POST']
          ]),
      'payload duplicado': () => rpc(tagsExtra: [
            [
              'payload',
              sha256
                  .convert(
                      utf8.encode('{"method":"supportedmethods","params":[]}'))
                  .toString()
            ]
          ]),
      'firma rota': () => rpc(romperFirma: true),
      'no admin': () => rpc(quien: ClavesNostr.generar()),
    };
    for (final entrada in invalidos.entries) {
      expect(await entrada.value(), 401, reason: entrada.key);
    }

    // El 27235 no se publica por WS ni se difunde a suscriptos.
    final espia = await t.conectar();
    espia.enviar([
      'REQ',
      'espia',
      {
        'kinds': [27235]
      }
    ]);
    expect((await espia.siguiente())[0], 'EOSE');
    final token = Evento.crear(admin, kind: 27235, content: '', tags: [
      ['u', 'ws://127.0.0.1:${t.puerto}'],
      ['method', 'POST'],
      ['payload', sha256.convert(utf8.encode('x')).toString()],
    ]);
    final ok = await publicar(cli, token);
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('NIP-98'));
    // Nada difundido: el próximo mensaje del espía es el EOSE de
    // un REQ nuevo, no un EVENT 27235.
    espia.enviar([
      'REQ',
      'espia2',
      {
        'kinds': [1]
      }
    ]);
    expect((await espia.siguiente())[0], 'EOSE');

    final info = await t.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(98));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
    await t.cerrar();
  });
}
