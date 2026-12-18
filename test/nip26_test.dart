/// Test NIP-26 por WebSocket: nota kind 1 firmada por el
/// delegado con tag `delegation` válido (token del delegante
/// sobre sha256 de la cadena de delegación, condiciones
/// kind + ventana created_at) en vivo y por REQ tal cual;
/// delegación con varios `kind=` acepta cualquiera de ellos;
/// sin tag entra como siempre. Rechazos sin guardar: token
/// de otro delegado, condiciones cambiadas tras firmar,
/// kind fuera de condiciones, created_at en la cota o fuera
/// de ventana, condición no soportada, sin condiciones,
/// tag duplicado / corto / con pubkey o token no hex.
/// NIP-11 declara 26 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/delegation.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-26: firma delegada con tag delegation', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final delegante = NostrKeys.generate();
    final delegado = NostrKeys.generate();
    final otro = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cDelegado = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec: kind=1 en ventana de 30 días.
    final condiciones =
        'kind=1&created_at>${ahora - 60}&created_at<${ahora + 2592000}';
    final delegada = Event.create(delegado,
        kind: 1,
        content: 'hola de parte del delegante',
        tags: [delegationTag(delegante, delegado.publicKey, condiciones)],
        createdAt: ahora);
    expect((await publicar(cDelegado, delegada))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], delegada.id);
    expect(m[2]['pubkey'], delegado.publicKey);
    expect(m[2]['tags'], contains(equals(delegada.tags[0])));

    // Varios kind= en la misma delegación: cualquiera vale.
    final multi = Event.create(delegado,
        kind: 1,
        content: 'kind entre varios',
        tags: [
          delegationTag(delegante, delegado.publicKey,
              'kind=0&kind=1&created_at>${ahora - 60}')
        ],
        createdAt: ahora + 1);
    expect((await publicar(cDelegado, multi))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], multi.id);

    // Sin tag entra como siempre, sin delegación que validar.
    final propia = Event.create(delegado,
        kind: 1, content: 'nota propia', createdAt: ahora + 2);
    expect((await publicar(cDelegado, propia))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], propia.id);
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: delegada, multi-kind y propia');

    final r = await pedir(cLector, 'q1', {
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {delegada.id, multi.id, propia.id});
    final servida = r.eventos.firstWhere((e) => e['id'] == delegada.id);
    expect(servida['tags'], contains(equals(delegada.tags[0])));

    final tokenBueno =
        delegationTag(delegante, delegado.publicKey, condiciones);
    final invalidos = <(String, List<List<String>>, int)>[
      // Token firmado para otro delegado, usado por este.
      (
        'token de otro delegado',
        [delegationTag(delegante, otro.publicKey, condiciones)],
        ahora + 10
      ),
      // Condiciones estiradas después de firmar el token.
      (
        'condiciones cambiadas',
        [
          [
            'delegation',
            delegante.publicKey,
            'kind=1&created_at>${ahora - 60}&created_at<${ahora + 9999999}',
            tokenBueno[3],
          ]
        ],
        ahora + 11
      ),
      // Kind del evento fuera de lo delegado (token válido).
      (
        'kind fuera de condiciones',
        [
          delegationTag(
              delegante, delegado.publicKey, 'kind=0&created_at>${ahora - 60}')
        ],
        ahora + 12
      ),
      // created_at igual a la cota: las cotas son estrictas.
      (
        'created_at en la cota',
        [
          delegationTag(
              delegante, delegado.publicKey, 'kind=1&created_at>$ahora')
        ],
        ahora
      ),
      (
        'created_at vencido',
        [
          delegationTag(
              delegante, delegado.publicKey, 'kind=1&created_at<$ahora')
        ],
        ahora + 13
      ),
      (
        'condición no soportada',
        [delegationTag(delegante, delegado.publicKey, 'kind=1&content=hola')],
        ahora + 14
      ),
      (
        'sin condiciones',
        [delegationTag(delegante, delegado.publicKey, '')],
        ahora + 15
      ),
      ('tag duplicado', [tokenBueno, tokenBueno], ahora + 16),
      (
        'tag corto',
        [
          ['delegation', delegante.publicKey, condiciones]
        ],
        ahora + 17
      ),
      (
        'pubkey delegante no hex',
        [
          ['delegation', 'zz', condiciones, tokenBueno[3]]
        ],
        ahora + 18
      ),
      (
        'token no hex',
        [
          ['delegation', delegante.publicKey, condiciones, 'zz']
        ],
        ahora + 19
      ),
    ];
    for (final (nombre, tags, creado) in invalidos) {
      final ev = Event.create(delegado,
          kind: 1, content: 'no debería entrar', tags: tags, createdAt: creado);
      final ok = await publicar(cDelegado, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-26'), reason: nombre);
    }

    final r2 = await pedir(cLector, 'q2', {
      'kinds': [1]
    });
    expect(r2.eventos.map((e) => e['id']).toSet(),
        {delegada.id, multi.id, propia.id});
    print('rechazos sin guardar: ${invalidos.length}');

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(26));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });

  // El token verificado se cachea (bench_delegacion.py): el
  // mismo tag en otra nota entra sin re-verificar, pero el
  // cache no envenena — mismo token con condiciones cambiadas
  // o para otro delegado sigue rechazado, y un token inválido
  // cacheado no tapa al válido.
  test('NIP-26: cache del token no cambia la semántica', () {
    final delegante = NostrKeys.generate();
    final delegado = NostrKeys.generate();
    final otro = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final tag = delegationTag(delegante, delegado.publicKey, 'kind=1');
    Event nota(NostrKeys autor, List<List<String>> tags, String texto) =>
        Event.create(autor,
            kind: 1, content: texto, tags: tags, createdAt: ahora);

    expect(invalidDelegationReason(nota(delegado, [tag], 'una')), isNull);
    expect(invalidDelegationReason(nota(delegado, [tag], 'otra')), isNull);
    // Condiciones cambiadas tras firmar: otro resumen, no verifica.
    final cambiadas = [
      'delegation',
      delegante.publicKey,
      'kind=1&created_at>0',
      tag[3]
    ];
    expect(invalidDelegationReason(nota(delegado, [cambiadas], 'x')),
        contains('no verifica'));
    // El mismo token presentado por otro delegado: no verifica.
    expect(invalidDelegationReason(nota(otro, [tag], 'x')),
        contains('no verifica'));
    // Y el válido sigue entrando después de los rechazos.
    expect(invalidDelegationReason(nota(delegado, [tag], 'tres')), isNull);
  });
}
