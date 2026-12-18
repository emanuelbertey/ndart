/// Difusión: los bytes por subId (prefijo + evento codificado
/// una vez, lib/broadcast.dart) tienen que ser idénticos al
/// utf8.encode(jsonEncode(['EVENT', subId, evento.toJson()]))
/// de antes, con escapes y unicode, y el mismo subId reusa
/// los mismos bytes cacheados (compartidos entre conexiones,
/// sin re-codificar por suscriptor).
import 'dart:convert';

import 'package:ndart/broadcast.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

void main() {
  final evento = Event(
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

  test('bytes idénticos a utf8.encode(jsonEncode entero), por subId', () {
    final textos = EventTexts(evento);
    for (final sub in ['sub-1', 'con "comillas"', 'áé-漢', '']) {
      final esperado = utf8.encode(jsonEncode(['EVENT', sub, evento.toJson()]));
      expect(textos.bytesFor(sub), esperado);
    }
  });

  test('toJsonBytes idéntico a utf8.encode(jsonEncode(toJson()))', () {
    // Controles sin escape corto (\u00XX), DEL, subrogados
    // sueltos (\udXXX, como jsonEncode) y pares válidos.
    for (final contenido in [
      '',
      '\u0001\u001f\u007f',
      '\ud800 suelto',
      'suelto \udfff',
      '\ud800\udc00 par',
      'x' * 5000,
    ]) {
      final e = Event(
        id: 'a' * 64,
        pubkey: 'b' * 64,
        createdAt: -5,
        kind: 1,
        tags: [
          ['t', contenido],
          <String>[],
        ],
        content: contenido,
        sig: '0' * 128,
      );
      expect(e.toJsonBytes(), utf8.encode(jsonEncode(e.toJson())),
          reason: contenido.codeUnits.take(10).toString());
    }
  });

  test('tagsJson idéntico a jsonEncode(tags)', () {
    for (final tags in <List<List<String>>>[
      [],
      [
        ['e', 'a' * 64, 'wss://relay.example.com', 'root'],
        ['p', 'b' * 64],
      ],
      [
        ['t', 'comillas " barra \\ salto\n tab\t'],
        ['x', '\u0001\u001f\u007f'],
        ['y', '\ud800 suelto y \udfff'],
        ['z', '\ud800\udc00 par ñandú 漢字 🎉'],
        <String>[],
        ['largo', 'x' * 5000],
      ],
    ]) {
      final e = Event(
        id: 'a' * 64,
        pubkey: 'b' * 64,
        createdAt: 1700000000,
        kind: 1,
        tags: tags,
        content: '',
        sig: '0' * 128,
      );
      expect(e.tagsJson(), jsonEncode(tags));
    }
  });

  test('prefijo y armado idénticos a la referencia, subIds raros', () {
    for (final sub in [
      '',
      'sub-1',
      '550e8400-e29b-41d4-a716-000000000000',
      'con "comillas" y \\ barra',
      'salto\ntab\tctrl\u0001\u001f',
      'del\u007f',
      'áé-漢-🎉',
      '\ud800 suelto',
      'suelto \udfff',
      'x' * 64,
    ]) {
      final prefijo = subscriptionEventPrefix(sub);
      expect(prefijo, utf8.encode('["EVENT",${jsonEncode(sub)},'),
          reason: sub.codeUnits.take(10).toString());
      final eventoBytes = evento.toJsonBytes();
      expect(assembleEventMessage(prefijo, eventoBytes),
          utf8.encode(jsonEncode(['EVENT', sub, evento.toJson()])),
          reason: sub.codeUnits.take(10).toString());
    }
  });

  test('mismo subId reusa los mismos bytes cacheados', () {
    final textos = EventTexts(evento);
    expect(identical(textos.bytesFor('x'), textos.bytesFor('x')), isTrue);
    expect(identical(textos.bytesFor('x'), textos.bytesFor('y')), isFalse);
  });
}
