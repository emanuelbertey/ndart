/// Cache de firma verificada en Event.validar: repetir el
/// mismo evento embebido (repost/zap/DVM/comunidad) no
/// re-verifica Schnorr en el hilo principal, pero la semántica
/// no cambia — el cache se consulta recién tras validateWithoutSignature,
/// así que un contenido tocado con el mismo id+sig cae en el
/// hash y otra sig es otra verificación.
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

Event _copia(Event e, {String? content, String? sig}) => Event(
      id: e.id,
      pubkey: e.pubkey,
      createdAt: e.createdAt,
      kind: e.kind,
      tags: e.tags,
      content: content ?? e.content,
      sig: sig ?? e.sig,
    );

void main() {
  final claves = ClavesNostr.desdePrivada('0' * 63 + '1');
  final nota =
      Event.create(claves, kind: 1, content: 'nota embebida', createdAt: 1000);

  test('válido repetido sigue válido', () {
    expect(nota.validate(), isNull);
    expect(_copia(nota).validate(), isNull);
  });

  test('contenido tocado con mismo id+sig no usa el cache', () {
    expect(nota.validate(), isNull); // llena el cache
    final tocada = _copia(nota, content: 'otra cosa');
    expect(tocada.validate(), contains('id no coincide'));
  });

  test('sig tocada es otra verificación y no verifica', () {
    expect(nota.validate(), isNull);
    final otraSig =
        (nota.sig.startsWith('0') ? '1' : '0') + nota.sig.substring(1);
    expect(_copia(nota, sig: otraSig).validate(),
        contains('firma Schnorr no verifica'));
    // Y la original sigue válida después del rechazo.
    expect(nota.validate(), isNull);
  });

  test('firma inválida repetida sigue inválida', () {
    final invalida = _copia(nota, sig: '0' * 128);
    expect(invalida.validate(), contains('firma Schnorr no verifica'));
    expect(invalida.validate(), contains('firma Schnorr no verifica'));
  });
}
