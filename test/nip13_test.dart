/// Test NIP-13: dificultad = bits cero iniciales del id
/// (ejemplos de la spec), minado con tag nonce y compromiso,
/// relay sin exigencia por defecto (min_pow_difficulty 0) y
/// relay con mínima 12 que rechaza con `pow:` lo no minado,
/// lo minado con compromiso bajo (suerte), lo que no alcanza
/// su compromiso, sin compromiso o con compromiso inválido.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/pow.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

/// Mina hasta [real] con el tag nonce que se le pase armar.
Evento minarCon(ClavesNostr claves, int real,
    List<String> Function(int nonce) tagNonce) {
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  for (var nonce = 0;; nonce++) {
    final tags = [tagNonce(nonce)];
    final id = Evento.calcularId(claves.publica, ts, 1, tags, 'pow');
    if (dificultadId(id) >= real) {
      return Evento(
          id: id,
          pubkey: claves.publica,
          createdAt: ts,
          kind: 1,
          tags: tags,
          content: 'pow',
          sig: claves.firmar(hexABytes(id)));
    }
  }
}

void main() {
  test('dificultadId: ejemplos de la spec NIP-13', () {
    expect(
        dificultadId(
            '000000000e9d97a1ab09fc381030b346cdd7a142ad57e6df0b46dc9bef6c7e2d'),
        36);
    expect(dificultadId('002f${'0' * 60}'), 10);
    expect(
        dificultadId(
            '000006d8c378af1779d2feebc7603a125d99eca0ccf1085959b307f64e5dd358'),
        21); // nota minada de la spec, compromiso 20
    expect(dificultadId('f${'0' * 63}'), 0);
    expect(dificultadId('7${'0' * 63}'), 1);
  });

  test('sin exigencia por defecto: no minado entra, NIP-11 declara 13',
      () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final c = await r.conectar();
    final ana = ClavesNostr.generar();
    final nota = Evento.crear(ana, kind: 1, content: 'sin minar');
    final ok = await publicar(c, nota);
    print('sin minar, relay por defecto -> $ok');
    expect(ok[2], isTrue, reason: '$ok');
    final info = await r.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']} '
        'limitation: ${info['limitation']}');
    expect(info['supported_nips'], contains(13));
    expect((info['limitation'] as Map)['min_pow_difficulty'], 0);
  });

  test('mínima 12: pow: a lo que no cumple, minado sí entra', () async {
    final r = await levantar(dificultadMinimaPow: 12);
    addTearDown(r.cerrar);
    final c = await r.conectar();
    final ana = ClavesNostr.generar();

    Future<void> rechazado(Evento e, String que) async {
      final ok = await publicar(c, e);
      print('$que (dificultad ${dificultadId(e.id)}) -> $ok');
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], startsWith('pow:'), reason: '$ok');
    }

    // Sin minar: dificultad casi seguro < 12; si por azar diera
    // >= 12 igual cae por falta de compromiso. Ambos son pow:.
    await rechazado(Evento.crear(ana, kind: 1, content: 'sin minar'), 'sin minar');
    // Minado de verdad a 12 con compromiso 4: tuvo suerte, no pasa.
    await rechazado(minarCon(ana, 12, (n) => ['nonce', '$n', '4']),
        'real >=12, compromiso 4');
    // Compromete 20 pero solo minó a 12: no cumplió lo prometido.
    await rechazado(minarCon(ana, 12, (n) => ['nonce', '$n', '20']),
        'real >=12, compromiso 20');
    // Sin compromiso y con compromiso inválido.
    await rechazado(
        minarCon(ana, 12, (n) => ['nonce', '$n']), 'sin compromiso');
    await rechazado(minarCon(ana, 12, (n) => ['nonce', '$n', 'x']),
        'compromiso inválido');
    expect(r.almacen.cantidad, 0);

    // Minado honesto a 12 con compromiso 12: entra y se guarda.
    final minado = minarPow(ana, kind: 1, content: 'minado', dificultad: 12);
    print('minado id=${minado.id} dificultad=${dificultadId(minado.id)} '
        'tags=${minado.tags}');
    expect(dificultadId(minado.id), greaterThanOrEqualTo(12));
    expect(dificultadComprometida(minado), 12);
    final ok = await publicar(c, minado);
    print('minado -> $ok');
    expect(ok[2], isTrue, reason: '$ok');
    expect(r.almacen.cantidad, 1);

    final info = await r.info11();
    expect((info['limitation'] as Map)['min_pow_difficulty'], 12);
  });
}
