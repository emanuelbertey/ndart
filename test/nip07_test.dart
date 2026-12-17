/// NIP-07: ventana `window.nostr` de cliente. Obligatorios
/// getPublicKey (hex) y signEvent (agrega id/pubkey/sig sin
/// mutar la entrada); opcionales nip44 encrypt/decrypt de ida
/// y vuelta entre dos ventanas y nip04 ausente (null, opcional
/// y deprecado). Entrada inválida no se firma. Por WebSocket:
/// la nota firmada por la ventana entra, se difunde y se baja
/// por REQ; el relay nunca ve la privada. NIP-11 declara 7.
import 'package:ndart/claves.dart';
import 'package:ndart/nip07.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('getPublicKey, signEvent y nip44 entre ventanas', () async {
    final clavesAna = ClavesNostr.generar();
    final VentanaNostr ana = VentanaNostrLocal(clavesAna);
    final VentanaNostr beto = VentanaNostrLocal(ClavesNostr.generar());
    final pubAna = await ana.getPublicKey();
    final pubBeto = await beto.getPublicKey();
    expect(pubAna, clavesAna.publica);
    expect(pubAna, matches(RegExp(r'^[0-9a-f]{64}$')));

    final tags = <List<String>>[
      ['t', 'nip07'],
    ];
    final sinFirmar = EventoSinFirmar(
        createdAt: 1700000000, kind: 1, tags: tags, content: 'hola ventana');
    // Mutar la lista del llamador no cambia lo que se firma.
    tags[0][1] = 'tocado';
    tags.add(['p', pubBeto]);
    final firmado = await ana.signEvent(sinFirmar);
    expect(firmado.pubkey, pubAna);
    expect(firmado.tags, [
      ['t', 'nip07']
    ]);
    expect(firmado.id, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(firmado.sig, matches(RegExp(r'^[0-9a-f]{128}$')));
    expect(firmado.validate(), isNull);

    // Desde el objeto de la página: id/pubkey/sig extra se
    // ignoran, los pone el firmante.
    final desdePagina = EventoSinFirmar.fromJson({
      'created_at': 1700000001,
      'kind': 1,
      'tags': [
        ['t', 'web']
      ],
      'content': 'desde la página',
      'id': '00' * 32,
      'pubkey': pubBeto,
      'sig': '00' * 64,
    });
    final firmado2 = await ana.signEvent(desdePagina);
    expect(firmado2.pubkey, pubAna);
    expect(firmado2.id, isNot('00' * 32));
    expect(firmado2.validate(), isNull);
    expect(desdePagina.toJson().keys, ['created_at', 'kind', 'tags', 'content']);

    // nip44 opcional presente: ida y vuelta entre ventanas, y
    // un tercero no descifra lo cifrado para Beto.
    expect(ana.nip44, isNotNull);
    final cifrado = await ana.nip44!.encrypt(pubBeto, 'secreto de ventana');
    expect(cifrado, isNot(contains('secreto')));
    expect(await beto.nip44!.decrypt(pubAna, cifrado), 'secreto de ventana');
    final VentanaNostr espia = VentanaNostrLocal(ClavesNostr.generar());
    await expectLater(espia.nip44!.decrypt(pubAna, cifrado), throwsA(anything));
    // nip04 opcional ausente: null comprobable, no texto claro.
    expect(ana.nip04, isNull);

    // Entrada inválida: no se firma a medias.
    expect(() => EventoSinFirmar(createdAt: -1, kind: 1, content: 'x'),
        throwsArgumentError);
    expect(() => EventoSinFirmar(createdAt: 1, kind: 65536, content: 'x'),
        throwsArgumentError);
    expect(
        () => EventoSinFirmar(createdAt: 1, kind: 1, tags: [[]], content: 'x'),
        throwsArgumentError);
    for (final malo in [
      'no-objeto',
      {'created_at': 'ayer', 'kind': 1, 'tags': [], 'content': 'x'},
      {'created_at': 1, 'kind': 1.5, 'tags': [], 'content': 'x'},
      {
        'created_at': 1,
        'kind': 1,
        'tags': [
          ['t', 7]
        ],
        'content': 'x'
      },
      {'created_at': 1, 'kind': 1, 'tags': 't', 'content': 'x'},
      {'created_at': 1, 'kind': 1, 'tags': []},
    ]) {
      expect(() => EventoSinFirmar.fromJson(malo), throwsFormatException,
          reason: '$malo');
    }
    await expectLater(ana.nip44!.encrypt('no-es-hex', 'x'), throwsA(anything));
  });

  test('NIP-07 por WebSocket: firmado por ventana, servido por relay',
      () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ventana = VentanaNostrLocal(ClavesNostr.generar());
    final lector = await rt.conectar();
    final cAutor = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    final nota = await ventana.signEvent(EventoSinFirmar(
        createdAt: ahora,
        kind: 1,
        tags: [
          ['t', 'nip07']
        ],
        content: 'firmado sin mostrar la privada'));
    expect((await publicar(cAutor, nota))[2], isTrue);
    final enVivo = await lector.siguiente();
    expect(enVivo[2]['id'], nota.id);
    expect(enVivo[2]['pubkey'], await ventana.getPublicKey());
    lector.enviar(['CLOSE', 'vivo']);

    final r = await pedir(lector, 'guardada', {
      'authors': [nota.pubkey],
      '#t': ['nip07'],
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(7));
  });
}
