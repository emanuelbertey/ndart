/// Cache de firma verificada en Evento.validar: repetir el
/// mismo evento embebido (repost/zap/DVM/comunidad) no
/// re-verifica Schnorr en el hilo principal, pero la semántica
/// no cambia — el cache se consulta recién tras validarSinFirma,
/// así que un contenido tocado con el mismo id+sig cae en el
/// hash y otra sig es otra verificación.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

Evento _copia(Evento e, {String? content, String? sig}) => Evento(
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
      Evento.crear(claves, kind: 1, content: 'nota embebida', createdAt: 1000);

  test('válido repetido sigue válido', () {
    expect(nota.validar(), isNull);
    expect(_copia(nota).validar(), isNull);
  });

  test('contenido tocado con mismo id+sig no usa el cache', () {
    expect(nota.validar(), isNull); // llena el cache
    final tocada = _copia(nota, content: 'otra cosa');
    expect(tocada.validar(), contains('id no coincide'));
  });

  test('sig tocada es otra verificación y no verifica', () {
    expect(nota.validar(), isNull);
    final otraSig =
        (nota.sig.startsWith('0') ? '1' : '0') + nota.sig.substring(1);
    expect(_copia(nota, sig: otraSig).validar(),
        contains('firma Schnorr no verifica'));
    // Y la original sigue válida después del rechazo.
    expect(nota.validar(), isNull);
  });

  test('firma inválida repetida sigue inválida', () {
    final invalida = _copia(nota, sig: '0' * 128);
    expect(invalida.validar(), contains('firma Schnorr no verifica'));
    expect(invalida.validar(), contains('firma Schnorr no verifica'));
  });
}
