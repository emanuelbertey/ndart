/// NIP-07: capacidad `window.nostr` para navegadores web.
/// Es interfaz de cliente/firmante, no del relay: la página
/// comprueba que el objeto existe y lo usa sin ver nunca la
/// clave privada. Debe definir `getPublicKey` (pubkey hex) y
/// `signEvent` (recibe {created_at, kind, tags, content} y
/// devuelve el evento con id, pubkey y sig agregados); puede
/// definir opcionalmente `nip04`/`nip44` encrypt/decrypt.
///
/// Acá eso es la interfaz [VentanaNostr] con una implementación
/// local de cliente ([VentanaNostrLocal]) sobre las claves del
/// proyecto: firma BIP-340 y nip44 con el cifrado NIP-44 v2 ya
/// probado. nip04 queda ausente (null): es opcional y está
/// deprecado, y el proyecto no tiene AES en Dart; fingirlo o
/// devolver texto en claro sería peor que no ofrecerlo, que es
/// justo lo que la spec permite comprobar antes de usarlo.
/// El relay no participa: recibe el evento ya firmado por
/// WebSocket como cualquier otro y nunca ve la privada.
library;

import 'claves.dart';
import 'evento.dart';
import 'nip44.dart';

/// Evento sin firmar que una página pasa a `signEvent`: solo
/// los cuatro campos de la spec. Valida al construirse (kind y
/// created_at en rango NIP-01, cada tag con al menos el nombre)
/// y copia los tags en profundidad, para que mutar la lista del
/// llamador después no cambie lo que se firma.
class EventoSinFirmar {
  EventoSinFirmar({
    required this.createdAt,
    required this.kind,
    List<List<String>> tags = const [],
    required this.content,
  }) : tags = [for (final t in tags) List<String>.of(t)] {
    if (kind < 0 || kind > 65535) {
      throw ArgumentError.value(kind, 'kind', 'fuera de 0..65535');
    }
    if (createdAt < 0) {
      throw ArgumentError.value(createdAt, 'createdAt', 'negativo');
    }
    if (this.tags.any((t) => t.isEmpty)) {
      throw ArgumentError.value(
          tags, 'tags', 'cada tag lleva al menos el nombre');
    }
  }

  final int createdAt;
  final int kind;
  final List<List<String>> tags;
  final String content;

  Map<String, dynamic> aJson() => {
        'created_at': createdAt,
        'kind': kind,
        'tags': tags,
        'content': content,
      };

  /// Desde el objeto que manda la página. Estricto en tipos
  /// (created_at/kind enteros, tags lista de listas de strings,
  /// content string): lo que no cumple es FormatException, no
  /// un evento firmado a medias. Campos extra (id/pubkey/sig
  /// que trajera el objeto) se ignoran: los pone el firmante.
  factory EventoSinFirmar.desdeJson(dynamic j) {
    if (j is! Map) {
      throw const FormatException('signEvent: se espera un objeto');
    }
    final createdAt = j['created_at'];
    final kind = j['kind'];
    final tagsCrudos = j['tags'];
    final content = j['content'];
    if (createdAt is! int || kind is! int || content is! String) {
      throw const FormatException(
          'signEvent: created_at/kind enteros y content string');
    }
    if (tagsCrudos is! List ||
        tagsCrudos.any((t) => t is! List || t.any((v) => v is! String))) {
      throw const FormatException(
          'signEvent: tags es lista de listas de strings');
    }
    return EventoSinFirmar(
      createdAt: createdAt,
      kind: kind,
      tags: [
        for (final t in tagsCrudos) [for (final v in t as List) v as String],
      ],
      content: content,
    );
  }
}

/// Par encrypt/decrypt opcional de la ventana (`nip04`/`nip44`
/// en la spec): cifra para la pubkey hex dada y descifra lo que
/// esa pubkey cifró para nosotros.
abstract class CifradoVentanaNostr {
  Future<String> encrypt(String pubkey, String plaintext);
  Future<String> decrypt(String pubkey, String ciphertext);
}

/// El objeto `window.nostr`: los dos métodos obligatorios y
/// los cifrados opcionales (null = no ofrecido, la página lo
/// comprueba antes de usarlo, como manda la spec).
abstract class VentanaNostr {
  Future<String> getPublicKey();
  Future<Evento> signEvent(EventoSinFirmar evento);
  CifradoVentanaNostr? get nip04 => null;
  CifradoVentanaNostr? get nip44 => null;
}

class _Nip44Ventana implements CifradoVentanaNostr {
  _Nip44Ventana(this._claves);
  final ClavesNostr _claves;

  @override
  Future<String> encrypt(String pubkey, String plaintext) async =>
      cifrarNip44(plaintext, claveConversacionNip44(_claves.privada, pubkey));

  @override
  Future<String> decrypt(String pubkey, String ciphertext) async =>
      descifrarNip44(
          ciphertext, claveConversacionNip44(_claves.privada, pubkey));
}

/// Ventana local de cliente: la privada vive solo acá, del lado
/// del firmante; hacia afuera salen la pubkey hex, eventos
/// firmados y textos cifrados NIP-44. No es código del relay.
class VentanaNostrLocal extends VentanaNostr {
  VentanaNostrLocal(this._claves);
  final ClavesNostr _claves;

  @override
  Future<String> getPublicKey() async => _claves.publica;

  @override
  Future<Evento> signEvent(EventoSinFirmar evento) async => Evento.crear(
        _claves,
        kind: evento.kind,
        content: evento.content,
        tags: [for (final t in evento.tags) List<String>.of(t)],
        createdAt: evento.createdAt,
      );

  @override
  CifradoVentanaNostr get nip44 => _Nip44Ventana(_claves);
  // nip04: ausente a propósito (opcional y deprecado, sin AES
  // en Dart en el proyecto); queda el null de la interfaz.
}
