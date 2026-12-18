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

  test('jsonArrayBytes idéntico a utf8.encode(jsonEncode), o null', () {
    // Las respuestas de control de Session.send: strings,
    // bool, int, null y listas anidadas (hints de EOSE).
    for (final mensaje in <List<dynamic>>[
      ['OK', 'a' * 64, true, ''],
      ['OK', 'a' * 64, false, 'invalid: ñandú 漢字 🎉 "x" \\ \n'],
      ['EOSE', 'sub-1'],
      [
        'EOSE',
        'sub-1',
        ['more', 'auth']
      ],
      ['NOTICE', 'ctrl\u0001\u001f del\u007f'],
      ['AUTH', '\ud800 suelto y \udfff'],
      ['NEG-ERR', 'sub', 'error', 1000],
      ['NEG-MSG', 'sub', 'cd' * 2048],
      ['X', -5, 0, null, true, false, <dynamic>[]],
      <dynamic>[],
    ]) {
      expect(jsonArrayBytes(mensaje), utf8.encode(jsonEncode(mensaje)),
          reason: mensaje.firstOrNull.toString());
    }
    // Lo que no es plano devuelve null y Session.send cae al
    // jsonEncode de antes: el mapa de COUNT/EVENT, un double
    // y una lista demasiado anidada o cíclica.
    expect(
        jsonArrayBytes([
          'COUNT',
          'q1',
          {'count': 42, 'approximate': false}
        ]),
        isNull);
    expect(jsonArrayBytes(['EVENT', 'sub', evento.toJson()]), isNull);
    expect(jsonArrayBytes(['X', 1.5]), isNull);
    var anidada = <dynamic>['fondo'];
    for (var i = 0; i < 20; i++) {
      anidada = [anidada];
    }
    expect(jsonArrayBytes(anidada), isNull);
    final ciclica = <dynamic>['OK'];
    ciclica.add(ciclica);
    expect(jsonArrayBytes(ciclica), isNull);
  });

  test('mismo subId reusa los mismos bytes cacheados', () {
    final textos = EventTexts(evento);
    expect(identical(textos.bytesFor('x'), textos.bytesFor('x')), isTrue);
    expect(identical(textos.bytesFor('x'), textos.bytesFor('y')), isFalse);
  });
}
