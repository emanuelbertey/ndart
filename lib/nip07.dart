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
///
/// NIP-07: the `window.nostr` capability for web browsers.
/// It is a client/signer interface, not a relay one: the
/// page checks that the object exists and uses it without
/// ever seeing the private key. It must define
/// `getPublicKey` (hex pubkey) and `signEvent` (takes
/// {created_at, kind, tags, content} and returns the event
/// with id, pubkey and sig added); it may optionally define
/// `nip04`/`nip44` encrypt/decrypt.
///
/// Here that is the [VentanaNostr] interface with a local
/// client implementation ([VentanaNostrLocal]) over the
/// project's keys: BIP-340 signing and nip44 with the
/// already-tested NIP-44 v2 encryption. nip04 stays absent
/// (null): it is optional and deprecated, and the project
/// has no AES in Dart; faking it or returning plaintext
/// would be worse than not offering it, which is exactly
/// what the spec lets pages check before using it. The
/// relay takes no part: it receives the already-signed
/// event over WebSocket like any other and never sees the
/// private key.
library;

import 'claves.dart';
import 'evento.dart';
import 'nip44.dart';

/// Evento sin firmar que una página pasa a `signEvent`: solo
/// los cuatro campos de la spec. Valida al construirse (kind y
/// created_at en rango NIP-01, cada tag con al menos el nombre)
/// y copia los tags en profundidad, para que mutar la lista del
/// llamador después no cambie lo que se firma.
///
/// Unsigned event a page passes to `signEvent`: only the
/// four fields of the spec. It validates on construction
/// (kind and created_at in NIP-01 range, every tag carrying
/// at least its name) and deep-copies the tags, so mutating
/// the caller's list afterwards does not change what gets
/// signed.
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

  /// Creation time, Unix seconds (the spec's `created_at`).
  final int createdAt;

  /// Event kind, 0..65535.
  final int kind;

  /// Tags, deep-copied at construction; each tag carries at
  /// least its name as the first element.
  final List<List<String>> tags;

  /// Event content, as the page supplied it.
  final String content;

  /// The four spec fields as a JSON-ready map, the shape a
  /// page sends to `signEvent`.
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
  ///
  /// From the object the page sends. Strict on types
  /// (created_at/kind integers, tags a list of lists of
  /// strings, content a string): anything else is a
  /// [FormatException], not a half-signed event. Extra
  /// fields (any id/pubkey/sig the object carried) are
  /// ignored: the signer sets those.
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
///
/// Optional encrypt/decrypt pair of the window (`nip04`/
/// `nip44` in the spec): encrypts for the given hex pubkey
/// and decrypts what that pubkey encrypted for us.
abstract class CifradoVentanaNostr {
  /// Encrypts [plaintext] for the hex [pubkey].
  Future<String> encrypt(String pubkey, String plaintext);

  /// Decrypts [ciphertext] that the hex [pubkey] encrypted
  /// for us.
  Future<String> decrypt(String pubkey, String ciphertext);
}

/// El objeto `window.nostr`: los dos métodos obligatorios y
/// los cifrados opcionales (null = no ofrecido, la página lo
/// comprueba antes de usarlo, como manda la spec).
///
/// The `window.nostr` object: the two mandatory methods
/// and the optional ciphers (null = not offered; the page
/// checks before using it, as the spec requires).
abstract class VentanaNostr {
  /// The signer's public key, hex.
  Future<String> getPublicKey();

  /// Signs [evento] and returns it with id, pubkey and sig
  /// filled in; the private key never leaves the signer.
  Future<Evento> signEvent(EventoSinFirmar evento);

  /// Optional NIP-04 cipher; null when not offered.
  CifradoVentanaNostr? get nip04 => null;

  /// Optional NIP-44 cipher; null when not offered.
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
///
/// Local client window: the private key lives only here,
/// on the signer's side; what leaves is the hex pubkey,
/// signed events and NIP-44 ciphertexts. This is not relay
/// code. nip04 is absent on purpose (optional, deprecated,
/// no AES in Dart in this project), so the interface's
/// null stands.
class VentanaNostrLocal extends VentanaNostr {
  /// Wraps the signer's [ClavesNostr]; the private key is
  /// used for signing and NIP-44 and never exposed.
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
