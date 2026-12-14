/// Guardas por nombre de tag (Evento.nombresTags): los
/// validadores "donde aparezca" salen enseguida si su tag no
/// está, sin escanear los tags de cada EVENT
/// (banco/bench_cadena_validacion.dart). Acá se verifica que
/// la guarda no cambia ningún rechazo: tag especial mal
/// formado sigue rechazado, bien formado pasa, y el kind
/// propio se valida entero aunque no traiga el tag especial.
import 'package:ndart/aviso_contenido.dart';
import 'package:ndart/contenido_externo.dart';
import 'package:ndart/emoji.dart';
import 'package:ndart/etiqueta.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/expiracion.dart';
import 'package:ndart/imeta.dart';
import 'package:ndart/manejador_app.dart';
import 'package:ndart/objetivo_zap.dart';
import 'package:ndart/perfil.dart';
import 'package:ndart/protegido.dart';
import 'package:ndart/zap.dart';
import 'package:test/test.dart';

final _hex = 'a' * 64;

Evento _evento(int kind, List<List<String>> tags, {String content = 'hola'}) =>
    Evento(
      id: _hex,
      pubkey: _hex,
      createdAt: 1700000000,
      kind: kind,
      tags: tags,
      content: content,
      sig: 'b' * 128,
    );

void main() {
  test('nombresTags junta nombres sin repetir, salta tag vacío', () {
    final e = _evento(1, [
      ['e', _hex],
      ['p', _hex],
      ['e', _hex],
      <String>[],
      ['t', 'tema'],
    ]);
    expect(e.nombresTags, {'e', 'p', 't'});
    expect(e.tieneTag('p'), isTrue);
    expect(e.tieneTag('zap'), isFalse);
    // Cacheado: la misma instancia en la segunda lectura.
    expect(identical(e.nombresTags, e.nombresTags), isTrue);
  });

  test('nota común sin tags especiales pasa toda la cadena', () {
    final e = _evento(1, [
      ['e', _hex],
      ['p', _hex],
      ['t', 'tema'],
    ]);
    expect(motivoZapInvalido(e), isNull);
    expect(motivoObjetivoZapInvalido(e), isNull);
    expect(motivoManejadorAppInvalido(e), isNull);
    expect(motivoImetaInvalido(e), isNull);
    expect(motivoContenidoExternoInvalido(e), isNull);
    expect(motivoPerfilInvalido(e), isNull);
    expect(motivoEmojiInvalido(e), isNull);
    expect(motivoAvisoContenidoInvalido(e), isNull);
    expect(motivoEtiquetaInvalida(e), isNull);
    expect(esProtegido(e), isFalse);
    expect(Expiracion.desdeEvento(e).error, isNull);
  });

  test('tag especial mal formado sigue rechazado en cualquier kind', () {
    expect(
        motivoZapInvalido(_evento(1, [
          ['zap', 'no-hex', 'wss://relay.example'],
        ])),
        isNotNull);
    expect(
        motivoObjetivoZapInvalido(_evento(1, [
          ['goal', 'no-hex'],
        ])),
        isNotNull);
    expect(
        motivoManejadorAppInvalido(_evento(1, [
          ['client', ''],
        ])),
        isNotNull);
    expect(
        motivoImetaInvalido(_evento(1, [
          ['imeta', 'url https://example.com/a.jpg'],
        ])),
        isNotNull);
    expect(
        motivoContenidoExternoInvalido(_evento(1, [
          ['i', 'isbn:9780765382030'],
        ])),
        isNotNull); // falta el k compañero
    expect(
        motivoPerfilInvalido(_evento(1, [
          ['t', 'Mayúscula'],
        ])),
        isNotNull);
    expect(
        motivoPerfilInvalido(_evento(1, [
          ['r', 'no-es-url'],
        ])),
        isNotNull);
    expect(
        motivoEmojiInvalido(_evento(1, [
          ['emoji', 'mal shortcode!', 'https://example.com/e.png'],
        ])),
        isNotNull);
    expect(
        motivoAvisoContenidoInvalido(_evento(1, [
          ['content-warning'],
          ['content-warning', 'otro'],
        ])),
        isNotNull);
    expect(
        motivoEtiquetaInvalida(_evento(1, [
          ['L', 'ugc'],
          ['l', 'tema'],
        ])),
        isNotNull); // l sin marca del namespace L
    expect(
        esProtegido(_evento(1, [
          ['-'],
        ])),
        isTrue);
    expect(
        Expiracion.desdeEvento(_evento(1, [
          ['expiration', 'mañana'],
        ])).error,
        isNotNull);
  });

  test('tag especial bien formado pasa', () {
    expect(
        motivoZapInvalido(_evento(1, [
          ['zap', _hex, 'wss://relay.example', '1'],
        ])),
        isNull);
    expect(
        motivoObjetivoZapInvalido(_evento(1, [
          ['goal', _hex],
        ])),
        isNull);
    expect(
        motivoManejadorAppInvalido(_evento(1, [
          ['client', 'mi-cliente'],
        ])),
        isNull);
    expect(
        motivoContenidoExternoInvalido(_evento(1, [
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn'],
        ])),
        isNull);
    expect(
        motivoEmojiInvalido(_evento(1, [
          ['emoji', 'ok', 'https://example.com/e.png'],
        ])),
        isNull);
    expect(
        motivoAvisoContenidoInvalido(_evento(1, [
          ['content-warning', 'spoiler'],
        ])),
        isNull);
    expect(
        motivoEtiquetaInvalida(_evento(1, [
          ['L', 'ugc'],
          ['l', 'tema', 'ugc'],
        ])),
        isNull);
    expect(
        Expiracion.desdeEvento(_evento(1, [
          ['expiration', '1893456000'],
        ])).timestamp,
        1893456000);
  });

  test('el kind propio se valida entero sin el tag especial', () {
    // 9041 sin amount/relays, 1985 sin l, 31989 sin d: la
    // guarda por tag no los deja pasar.
    expect(motivoObjetivoZapInvalido(_evento(9041, [])), isNotNull);
    expect(
        motivoEtiquetaInvalida(_evento(1985, [
          ['e', _hex],
        ])),
        isNotNull);
    expect(motivoManejadorAppInvalido(_evento(31989, [])), isNotNull);
    expect(motivoZapInvalido(_evento(9735, [], content: '')), isNotNull);
    expect(motivoPerfilInvalido(_evento(0, [], content: 'no json')), isNotNull);
  });
}
