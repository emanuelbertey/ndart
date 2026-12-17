/// NIP-07: the `window.nostr` capability for web browsers.
/// It is a client/signer interface, not a relay one: the
/// page checks that the object exists and uses it without
/// ever seeing the private key. It must define
/// `getPublicKey` (hex pubkey) and `signEvent` (takes
/// {created_at, kind, tags, content} and returns the event
/// with id, pubkey and sig added); it may optionally define
/// `nip04`/`nip44` encrypt/decrypt.
///
/// Here that is the [NostrWindow] interface with a local
/// client implementation ([LocalNostrWindow]) over the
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

import 'keys.dart';
import 'event.dart';
import 'nip44.dart';

/// Unsigned event a page passes to `signEvent`: only the
/// four fields of the spec. It validates on construction
/// (kind and created_at in NIP-01 range, every tag carrying
/// at least its name) and deep-copies the tags, so mutating
/// the caller's list afterwards does not change what gets
/// signed.
class UnsignedEvent {
  UnsignedEvent({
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
  Map<String, dynamic> toJson() => {
        'created_at': createdAt,
        'kind': kind,
        'tags': tags,
        'content': content,
      };

  /// From the object the page sends. Strict on types
  /// (created_at/kind integers, tags a list of lists of
  /// strings, content a string): anything else is a
  /// [FormatException], not a half-signed event. Extra
  /// fields (any id/pubkey/sig the object carried) are
  /// ignored: the signer sets those.
  factory UnsignedEvent.fromJson(dynamic j) {
    if (j is! Map) {
      throw const FormatException('signEvent: se espera un objeto');
    }
    final createdAt = j['created_at'];
    final kind = j['kind'];
    final rawTags = j['tags'];
    final content = j['content'];
    if (createdAt is! int || kind is! int || content is! String) {
      throw const FormatException(
          'signEvent: created_at/kind enteros y content string');
    }
    if (rawTags is! List ||
        rawTags.any((t) => t is! List || t.any((v) => v is! String))) {
      throw const FormatException(
          'signEvent: tags es lista de listas de strings');
    }
    return UnsignedEvent(
      createdAt: createdAt,
      kind: kind,
      tags: [
        for (final t in rawTags) [for (final v in t as List) v as String],
      ],
      content: content,
    );
  }
}

/// Optional encrypt/decrypt pair of the window (`nip04`/
/// `nip44` in the spec): encrypts for the given hex pubkey
/// and decrypts what that pubkey encrypted for us.
abstract class NostrWindowCipher {
  /// Encrypts [plaintext] for the hex [pubkey].
  Future<String> encrypt(String pubkey, String plaintext);

  /// Decrypts [ciphertext] that the hex [pubkey] encrypted
  /// for us.
  Future<String> decrypt(String pubkey, String ciphertext);
}

/// The `window.nostr` object: the two mandatory methods
/// and the optional ciphers (null = not offered; the page
/// checks before using it, as the spec requires).
abstract class NostrWindow {
  /// The signer's public key, hex.
  Future<String> getPublicKey();

  /// Signs [event] and returns it with id, pubkey and sig
  /// filled in; the private key never leaves the signer.
  Future<Event> signEvent(UnsignedEvent event);

  /// Optional NIP-04 cipher; null when not offered.
  NostrWindowCipher? get nip04 => null;

  /// Optional NIP-44 cipher; null when not offered.
  NostrWindowCipher? get nip44 => null;
}

class _Nip44WindowCipher implements NostrWindowCipher {
  _Nip44WindowCipher(this._keys);
  final NostrKeys _keys;

  @override
  Future<String> encrypt(String pubkey, String plaintext) async =>
      encryptNip44(plaintext, conversationKeyNip44(_keys.privateKey, pubkey));

  @override
  Future<String> decrypt(String pubkey, String ciphertext) async =>
      decryptNip44(ciphertext, conversationKeyNip44(_keys.privateKey, pubkey));
}

/// Local client window: the private key lives only here,
/// on the signer's side; what leaves is the hex pubkey,
/// signed events and NIP-44 ciphertexts. This is not relay
/// code. nip04 is absent on purpose (optional, deprecated,
/// no AES in Dart in this project), so the interface's
/// null stands.
class LocalNostrWindow extends NostrWindow {
  /// Wraps the signer's [NostrKeys]; the private key is
  /// used for signing and NIP-44 and never exposed.
  LocalNostrWindow(this._keys);
  final NostrKeys _keys;

  @override
  Future<String> getPublicKey() async => _keys.publicKey;

  @override
  Future<Event> signEvent(UnsignedEvent event) async => Event.create(
        _keys,
        kind: event.kind,
        content: event.content,
        tags: [for (final t in event.tags) List<String>.of(t)],
        createdAt: event.createdAt,
      );

  @override
  NostrWindowCipher get nip44 => _Nip44WindowCipher(_keys);
  // nip04: absent on purpose (optional and deprecated, no
  // AES in Dart in the project); the interface null stands.
}
