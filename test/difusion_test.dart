/// Difusión: el texto por subId (prefijo + evento codificado una
/// vez, lib/difusion.dart) tiene que ser idéntico al
/// jsonEncode(['EVENT', subId, evento.aJson()]) de antes, con
/// escapes y unicode, y los bytes los UTF-8 reales.
import 'dart:convert';

import 'package:ndart/difusion.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

void main() {
  final evento = Evento(
    id: 'a' * 64,
    pubkey: 'b' * 64,
    createdAt: 1700000000,
    kind: 1,
    tags: [
      ['t', 'tema "con" comillas'],
      ['p', 'c' * 64],
    ],
    content: 'ñandú 漢字 🎉\n"escape" \\ barra',
    sig: '0' * 128,
  );

  test('texto y bytes idénticos a jsonEncode entero, por subId', () {
    final textos = TextosEvento(evento);
    for (final sub in ['sub-1', 'con "comillas"', 'áé-漢', '']) {
      final (texto, bytes) = textos.para(sub);
      final esperado = jsonEncode(['EVENT', sub, evento.aJson()]);
      expect(texto, esperado);
      expect(bytes, utf8.encode(esperado).length);
    }
  });

  test('mismo subId reusa la misma cadena cacheada', () {
    final textos = TextosEvento(evento);
    expect(identical(textos.para('x').$1, textos.para('x').$1), isTrue);
  });
}
