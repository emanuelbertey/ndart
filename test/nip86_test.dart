/// NIP-86: JSON-RPC HTTP con NIP-98 de admin; 401 sin admin,
/// banpubkey/banevent/kinds/blockip/changerelayname/claims/roles.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-86 gestión con admin NIP-98', () async {
    final admin = NostrKeys.generate();
    final t = await levantar(admins: {admin.publicKey});
    final yo = NostrKeys.generate();
    final cli = await t.conectar();

    Future<({int estado, Map<String, dynamic> cuerpo})> rpc(
        String metodo, List<dynamic> params,
        {NostrKeys? quien}) async {
      final cuerpo = jsonEncode({'method': metodo, 'params': params});
      final cliente = HttpClient();
      final req =
          await cliente.postUrl(Uri.parse('http://127.0.0.1:${t.puerto}/'));
      req.headers.contentType = ContentType('application', 'nostr+json+rpc');
      if (quien != null) {
        final auth = Event.create(quien, kind: 27235, content: '', tags: [
          ['u', 'ws://127.0.0.1:${t.puerto}'],
          ['method', 'POST'],
          ['payload', sha256.convert(utf8.encode(cuerpo)).toString()],
        ]);
        req.headers.set('authorization',
            'Nostr ${base64Encode(utf8.encode(jsonEncode(auth.toJson())))}');
      }
      req.write(cuerpo);
      final resp = await req.close();
      final texto = await resp.transform(utf8.decoder).join();
      cliente.close();
      return (
        estado: resp.statusCode,
        cuerpo: jsonDecode(texto) as Map<String, dynamic>
      );
    }

    expect((await rpc('supportedmethods', [])).estado, 401);
    expect((await rpc('supportedmethods', [], quien: yo)).estado, 401);
    var r = await rpc('supportedmethods', [], quien: admin);
    expect(r.estado, 200);
    expect(r.cuerpo['result'], contains('banpubkey'));
    expect((r.cuerpo['result'] as List).length, 32);

    // banpubkey bloquea publicar; unban lo libera.
    await rpc('banpubkey', [yo.publicKey, 'spam'], quien: admin);
    r = await rpc('listbannedpubkeys', [], quien: admin);
    expect((r.cuerpo['result'] as List).single['pubkey'], yo.publicKey);
    var ok = await publicar(cli, Event.create(yo, kind: 1, content: 'x'));
    expect(ok[2], isFalse);
    await rpc('unbanpubkey', [yo.publicKey], quien: admin);
    final nota = Event.create(yo, kind: 1, content: 'hola');
    expect((await publicar(cli, nota))[2], isTrue);

    // banevent borra el evento.
    await rpc('banevent', [nota.id, 'malo'], quien: admin);
    var pedido = await pedir(cli, 'a', {
      'kinds': [1]
    });
    expect(pedido.eventos, isEmpty);
    r = await rpc('listbannedevents', [], quien: admin);
    expect((r.cuerpo['result'] as List).single['id'], nota.id);

    // disallowkind / allowkind.
    await rpc('disallowkind', [1], quien: admin);
    ok = await publicar(cli, Event.create(yo, kind: 1, content: 'y'));
    expect(ok[2], isFalse);
    r = await rpc('listdisallowedkinds', [], quien: admin);
    expect(r.cuerpo['result'], [1]);
    await rpc('allowkind', [1], quien: admin);
    expect((await publicar(cli, Event.create(yo, kind: 1, content: 'z')))[2],
        isTrue);

    // changerelayname se refleja en NIP-11.
    await rpc('changerelayname', ['mi relay'], quien: admin);
    expect((await t.info11())['name'], 'mi relay');

    // createclaim usable en join NIP-43.
    await rpc('createclaim', ['codigo-secreto'], quien: admin);
    r = await rpc('listclaims', [], quien: admin);
    expect(r.cuerpo['result'], contains('codigo-secreto'));
    await autenticar(cli, yo);
    ok = await publicar(
        cli,
        Event.create(yo, kind: 28934, content: '', tags: [
          ['-'],
          ['claim', 'codigo-secreto'],
        ]));
    expect(ok[2], isTrue, reason: '$ok');

    // Roles: crear publica 33534, asignar se ve en 13534.
    await rpc('createrole', ['mod', 'Moderador', 'cuida', 255, 1],
        quien: admin);
    pedido = await pedir(cli, 'rol', {
      'kinds': [33534]
    });
    expect(pedido.eventos.single['pubkey'], t.identidad.publicKey);
    await rpc('assignrole', [yo.publicKey, 'mod'], quien: admin);
    pedido = await pedir(cli, 'lista', {
      'kinds': [13534]
    });
    final miembros = (pedido.eventos.single['tags'] as List).cast<List>();
    expect(
        miembros.any(
            (x) => x[0] == 'member' && x[1] == yo.publicKey && x[2] == 'mod'),
        isTrue);
    r = await rpc('listeventsneedingmoderation', [], quien: admin);
    expect(r.cuerpo['result'], isEmpty);

    // allowpubkey: con allowlist solo publica quien está; sin
    // allowlist (vacía) vuelve a publicar cualquiera. El handler
    // chequea existencia LIMIT 1, no carga la lista por evento
    // (banco/bench_allowlist.py).
    await rpc('allowpubkey', [admin.publicKey], quien: admin);
    ok = await publicar(cli, Event.create(yo, kind: 1, content: 'fuera'));
    expect(ok[2], isFalse);
    await rpc('allowpubkey', [yo.publicKey], quien: admin);
    expect(
        (await publicar(cli, Event.create(yo, kind: 1, content: 'dentro')))[2],
        isTrue);
    await rpc('unallowpubkey', [admin.publicKey], quien: admin);
    await rpc('unallowpubkey', [yo.publicKey], quien: admin);
    expect(
        (await publicar(cli, Event.create(yo, kind: 1, content: 'libre')))[2],
        isTrue);

    // blockip: 127.0.0.1 bloqueada -> HTTP 403 (al final, corta todo).
    await rpc('blockip', ['127.0.0.1', 'prueba'], quien: admin);
    final cliente = HttpClient();
    final req =
        await cliente.getUrl(Uri.parse('http://127.0.0.1:${t.puerto}/'));
    final resp = await req.close();
    expect(resp.statusCode, 403);
    cliente.close();
    await t.cerrar();
  });
}
