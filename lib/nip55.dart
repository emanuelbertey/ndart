/// NIP-55 is the Android signer protocol between
/// a client and a signer app on the same device, not a relay
/// protocol. The client never handles the private key; the
/// signer approves or rejects each request. Three transports
/// carry the same meaning: Intents (`nostrsigner:<payload>`
/// plus extras), the Content Resolver
/// (`content://<package>.<TYPE>`, remembered permissions
/// only, in the background), and the web form (`nostrsigner:`
/// URL with a callbackUrl or the clipboard). All pubkeys are
/// hex.
///
/// This file is the validated request/result model, the
/// builders/parsers for each transport, and a local signer
/// ([LocalAndroidSigner]) over this project's keys: BIP-340
/// signing and nip44 with the already-tested NIP-44 v2
/// encryption. nip04 and the `anon` tag of decrypt_zap_event
/// (NIP-04 encryption) are not faked: with no AES in Dart in
/// this project they throw [UnsupportedError], just as the
/// NIP-07 window leaves nip04 absent. The relay does not take
/// part: it receives the already-signed event over WebSocket
/// and never sees the private key.
library;

import 'dart:convert';
import 'dart:io' show gzip;

import 'keys.dart';
import 'event.dart';
import 'nip07.dart' show UnsignedEvent;
import 'nip44.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _package = RegExp(r'^[a-zA-Z][\w]*(\.[a-zA-Z][\w]*)+$');

/// The methods from the spec table, with their wire name.
enum Nip55Method {
  getPublicKey('get_public_key'),
  signEvent('sign_event'),
  nip04Encrypt('nip04_encrypt'),
  nip44Encrypt('nip44_encrypt'),
  nip04Decrypt('nip04_decrypt'),
  nip44Decrypt('nip44_decrypt'),
  decryptZapEvent('decrypt_zap_event');

  /// Creates a method with its wire [name].
  const Nip55Method(this.name);

  /// Wire name, for example `sign_event`.
  final String name;

  /// Content Resolver type: `content://<package>.SIGN_EVENT`.
  String get contentResolverType => name.toUpperCase();

  /// Whether this is an encrypt/decrypt method, which needs
  /// the other party's pubkey.
  bool get isCipher =>
      this == nip04Encrypt ||
      this == nip44Encrypt ||
      this == nip04Decrypt ||
      this == nip44Decrypt;

  /// Parses a wire name; unknown names throw [FormatException].
  static Nip55Method fromName(String name) {
    for (final m in values) {
      if (m.name == name) return m;
    }
    throw FormatException('NIP-55: método desconocido: $name');
  }
}

/// A permission the client may ask to pre-authorize together
/// with `get_public_key`: `{type, kind?}`. The kind only
/// makes sense for sign_event; on any other method it is an
/// error.
class Nip55Permission {
  /// Creates a permission for [method], optionally limited
  /// to one event [kind] (sign_event only, 0..65535).
  Nip55Permission(this.method, {this.kind}) {
    if (kind != null && method != Nip55Method.signEvent) {
      throw ArgumentError.value(
        kind,
        'kind',
        'solo sign_event lleva kind en el permiso',
      );
    }
    if (kind != null && (kind! < 0 || kind! > 65535)) {
      throw ArgumentError.value(kind, 'kind', 'fuera de 0..65535');
    }
  }

  /// Method this permission covers.
  final Nip55Method method;

  /// Event kind it is limited to, or null for every kind.
  final int? kind;

  /// JSON form sent in the `permissions` extra.
  Map<String, dynamic> toJson() => {
    'type': method.name,
    if (kind != null) 'kind': kind,
  };

  /// Parses the `{type, kind?}` JSON form.
  factory Nip55Permission.fromJson(dynamic j) {
    if (j is! Map || j['type'] is! String) {
      throw const FormatException('permiso NIP-55: {type, kind?}');
    }
    final kind = j['kind'];
    if (kind != null && kind is! int) {
      throw const FormatException('permiso NIP-55: kind entero');
    }
    return Nip55Permission(
      Nip55Method.fromName(j['type'] as String),
      kind: kind as int?,
    );
  }

  /// Whether this remembered permission covers a request:
  /// sign_event with a kind covers only that kind; without
  /// a kind it covers all of them.
  bool covers(Nip55Request s) =>
      method == s.method && (kind == null || kind == s.eventKind);

  @override
  bool operator ==(Object other) =>
      other is Nip55Permission && other.method == method && other.kind == kind;

  @override
  int get hashCode => Object.hash(method, kind);
}

/// A request validated against the method table: empty
/// payload for get_public_key (with optional permissions),
/// event JSON for sign_event/decrypt_zap_event, and text for
/// encrypt/decrypt (with the other party's pubkey required).
/// current_user and id are optional; pubkeys are always
/// 64-character hex.
class Nip55Request {
  /// Creates and validates a request for [method].
  Nip55Request({
    required this.method,
    this.payload = '',
    this.pubkey,
    this.currentUser,
    this.id,
    this.permissions = const [],
  }) {
    if (method == Nip55Method.getPublicKey && payload.isNotEmpty) {
      throw ArgumentError.value(
        payload,
        'payload',
        'get_public_key lleva payload vacío',
      );
    }
    if (permissions.isNotEmpty && method != Nip55Method.getPublicKey) {
      throw ArgumentError.value(
        permissions,
        'permissions',
        'solo get_public_key lleva permissions',
      );
    }
    if (method.isCipher && (pubkey == null || !_hex64.hasMatch(pubkey!))) {
      throw ArgumentError.value(
        pubkey,
        'pubkey',
        'cifrar/descifrar exige pubkey hex64',
      );
    }
    if (!method.isCipher && pubkey != null) {
      throw ArgumentError.value(
        pubkey,
        'pubkey',
        'este método no lleva pubkey',
      );
    }
    if (currentUser != null && !_hex64.hasMatch(currentUser!)) {
      throw ArgumentError.value(currentUser, 'currentUser', 'pubkey hex64');
    }
    if (method == Nip55Method.signEvent ||
        method == Nip55Method.decryptZapEvent) {
      // The payload is the event JSON: it must parse as an
      // object; sign_event also needs the signable fields.
      final j = _jsonObject(payload, method.name);
      if (method == Nip55Method.signEvent) UnsignedEvent.fromJson(j);
    }
  }

  final Nip55Method method;

  /// Payload: empty, event JSON, or text, per method.
  final String payload;

  /// Other party's pubkey; encrypt/decrypt only.
  final String? pubkey;

  /// Expected signer user pubkey, when known.
  final String? currentUser;

  /// Client-chosen id echoed back in the result.
  final String? id;

  /// Permissions to pre-authorize; get_public_key only.
  final List<Nip55Permission> permissions;

  /// Kind of the payload event (sign_event), for permissions.
  int? get eventKind {
    if (method != Nip55Method.signEvent) return null;
    return (_jsonObject(payload, method.name))['kind'] as int?;
  }

  static Map<String, dynamic> _jsonObject(String payload, String method) {
    final dynamic j;
    try {
      j = jsonDecode(payload);
    } on FormatException {
      throw FormatException('NIP-55 $method: payload no es JSON');
    }
    if (j is! Map<String, dynamic>) {
      throw FormatException('NIP-55 $method: payload no es un objeto');
    }
    return j;
  }
}

/// The signer's result: `result` (pubkey, signature,
/// ciphertext or plaintext), `id` echoing the request,
/// signed `event` only for sign_event, `package` only for
/// get_public_key, and `rejected` when the user rejected it
/// (with RESULT_OK; a different resultCode is a signer
/// failure, not a rejection).
class Nip55Result {
  /// Creates a signer result.
  const Nip55Result({
    this.result,
    this.id,
    this.event,
    this.package,
    this.rejected = false,
  });

  /// Android's Activity.RESULT_OK.
  static const resultOk = -1;

  /// Pubkey, signature, ciphertext or plaintext.
  final String? result;
  final String? id;

  /// Signed event JSON; sign_event only.
  final String? event;

  /// Signer package; get_public_key only.
  final String? package;

  /// Whether the user rejected the request.
  final bool rejected;

  /// Return-intent extras, exactly as the client reads them.
  Map<String, Object?> toExtras() => {
    if (result != null) 'result': result,
    if (id != null) 'id': id,
    if (event != null) 'event': event,
    if (package != null) 'package': package,
    if (rejected) 'rejected': true,
  };

  /// Reads the return intent: a resultCode other than
  /// RESULT_OK is a signer failure ([StateError]), while
  /// rejected=true is a user rejection; the two are not
  /// confused, as the spec requires.
  factory Nip55Result.fromIntent(int resultCode, Map<String, Object?> extras) {
    if (resultCode != resultOk) {
      throw StateError('NIP-55: el firmante falló (resultCode $resultCode)');
    }
    String? text(String key) {
      final v = extras[key];
      if (v != null && v is! String) {
        throw FormatException('NIP-55: extra $key no es string');
      }
      return v as String?;
    }

    return Nip55Result(
      result: text('result'),
      id: text('id'),
      event: text('event'),
      package: text('package'),
      rejected: extras['rejected'] == true,
    );
  }

  /// JSON form used inside the batched `results` extra.
  Map<String, dynamic> toJson() => {
    if (package != null) 'package': package,
    if (result != null) 'result': result,
    if (id != null) 'id': id,
  };

  /// Parses one entry of the batched `results` JSON.
  factory Nip55Result.fromJson(dynamic j) {
    if (j is! Map) {
      throw const FormatException('resultado NIP-55: se espera objeto');
    }
    String? text(String key) {
      final v = j[key];
      if (v != null && v is! String) {
        throw FormatException('NIP-55: $key no es string');
      }
      return v as String?;
    }

    return Nip55Result(
      package: text('package'),
      result: text('result'),
      id: text('id'),
    );
  }
}

/// Several sign_event calls without reopening the signer:
/// the `results` extra is the JSON list of results.
String encodeNip55Results(List<Nip55Result> results) =>
    jsonEncode([for (final r in results) r.toJson()]);

/// Parses the batched `results` JSON list.
List<Nip55Result> decodeNip55Results(String json) {
  final dynamic j;
  try {
    j = jsonDecode(json);
  } on FormatException {
    throw const FormatException('NIP-55: results no es JSON');
  }
  if (j is! List) {
    throw const FormatException('NIP-55: results es una lista');
  }
  return [for (final r in j) Nip55Result.fromJson(r)];
}

/// An intent ready to launch: `nostrsigner:<payload>` URI,
/// target package (omitted only for get_public_key, when
/// the signer is not known yet), and extras.
({String uri, String? package, Map<String, Object?> extras}) nip55Intent(
  Nip55Request s, {
  String? package,
}) {
  if (package == null && s.method != Nip55Method.getPublicKey) {
    throw ArgumentError.value(
      package,
      'package',
      'solo get_public_key omite el package del firmante',
    );
  }
  if (package != null && !_package.hasMatch(package)) {
    throw ArgumentError.value(package, 'package', 'package Android');
  }
  return (
    uri: 'nostrsigner:${s.payload}',
    package: package,
    extras: {
      'type': s.method.name,
      if (s.id != null) 'id': s.id,
      if (s.currentUser != null) 'current_user': s.currentUser,
      if (s.pubkey != null) 'pubkey': s.pubkey,
      if (s.permissions.isNotEmpty)
        'permissions': jsonEncode([for (final p in s.permissions) p.toJson()]),
    },
  );
}

/// A Content Resolver query: URI per type and selectionArgs
/// in the fixed order [payload, pubkey, current_user]
/// (empty where not applicable, as in the spec example).
({String uri, List<String> selectionArgs}) nip55ContentResolver(
  Nip55Request s,
  String package,
) {
  if (!_package.hasMatch(package)) {
    throw ArgumentError.value(package, 'package', 'package Android');
  }
  return (
    uri: 'content://$package.${s.method.contentResolverType}',
    selectionArgs: [s.payload, s.pubkey ?? '', s.currentUser ?? ''],
  );
}

/// Web URL `nostrsigner:<payload>?type=...`: without a
/// callbackUrl the result goes to the clipboard. returnType
/// signature|event and compressionType none|gzip only make
/// sense when signing.
String nip55WebUrl(
  Nip55Request s, {
  String? callbackUrl,
  String? returnType,
  String compressionType = 'none',
}) {
  if (returnType != null &&
      returnType != 'signature' &&
      returnType != 'event') {
    throw ArgumentError.value(returnType, 'returnType', 'signature o event');
  }
  if (compressionType != 'none' && compressionType != 'gzip') {
    throw ArgumentError.value(
      compressionType,
      'compressionType',
      'none o gzip',
    );
  }
  final query = {
    'type': s.method.name,
    if (s.pubkey != null) 'pubkey': s.pubkey!,
    if (callbackUrl != null) 'callbackUrl': callbackUrl,
    if (returnType != null) 'returnType': returnType,
    if (compressionType != 'none') 'compressionType': compressionType,
  };
  final qs = query.entries
      .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');
  return 'nostrsigner:${Uri.encodeComponent(s.payload)}?$qs';
}

/// Parses the web URL back into a request plus callbackUrl.
({
  Nip55Request request,
  String? callbackUrl,
  String? returnType,
  String compressionType,
})
parseNip55WebUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'nostrsigner') {
    throw FormatException('NIP-55: URL no es nostrsigner:', url);
  }
  final q = uri.queryParameters;
  final type = q['type'];
  if (type == null) {
    throw FormatException('NIP-55: falta type en la URL', url);
  }
  final compression = q['compressionType'] ?? 'none';
  if (compression != 'none' && compression != 'gzip') {
    throw FormatException('NIP-55: compressionType $compression', url);
  }
  return (
    request: Nip55Request(
      method: Nip55Method.fromName(type),
      payload: Uri.decodeComponent(uri.path),
      pubkey: q['pubkey'],
    ),
    callbackUrl: q['callbackUrl'],
    returnType: q['returnType'],
    compressionType: compression,
  );
}

/// Event returned with compressionType=gzip: `"Signer1"`
/// plus Base64(gzip(event JSON)), because of intent and URL
/// length limits.
String compressNip55Event(String eventJson) =>
    'Signer1${base64Encode(gzip.encode(utf8.encode(eventJson)))}';

/// Reverses [compressNip55Event].
String decompressNip55Event(String compressed) {
  if (!compressed.startsWith('Signer1')) {
    throw const FormatException('NIP-55: falta el prefijo Signer1');
  }
  try {
    return utf8.decode(
      gzip.decode(base64Decode(compressed.substring('Signer1'.length))),
    );
  } on FormatException {
    throw const FormatException('NIP-55: gzip/base64 inválido');
  }
}

/// Local client signer: the private key lives only here. It
/// serves already-validated requests; `approved` simulates
/// the user's decision in the Intent (rejection is
/// `rejected`, not an error). Over the Content Resolver it
/// only answers when the permission is remembered: with no
/// record, or a foreign current_user, it returns null (the
/// client falls back to the Intent), and with a remembered
/// rejection it returns the rejected column (the client must
/// NOT fall back to the Intent).
class LocalAndroidSigner {
  /// Creates a local signer holding the keys, announcing
  /// itself as the Android [package].
  LocalAndroidSigner(this._keys, {required this.package}) {
    if (!_package.hasMatch(package)) {
      throw ArgumentError.value(package, 'package', 'package Android');
    }
  }

  final NostrKeys _keys;

  /// Android package name this signer announces.
  final String package;

  /// Permissions remembered for Content Resolver answers.
  final Set<Nip55Permission> rememberedPermissions = {};

  /// Rejections remembered for Content Resolver answers.
  final Set<Nip55Permission> rememberedRejections = {};

  /// This signer's user pubkey, in hex.
  String get userPubkey => _keys.publicKey;

  /// Serves one validated request, as the Intent flow does.
  Nip55Result serve(Nip55Request s, {bool approved = true}) {
    if (!approved) return Nip55Result(id: s.id, rejected: true);
    if (s.currentUser != null && s.currentUser != userPubkey) {
      return Nip55Result(id: s.id, rejected: true);
    }
    switch (s.method) {
      case Nip55Method.getPublicKey:
        return Nip55Result(result: userPubkey, id: s.id, package: package);
      case Nip55Method.signEvent:
        final unsigned = UnsignedEvent.fromJson(jsonDecode(s.payload));
        final signed = Event.create(
          _keys,
          kind: unsigned.kind,
          content: unsigned.content,
          tags: [for (final t in unsigned.tags) List<String>.of(t)],
          createdAt: unsigned.createdAt,
        );
        return Nip55Result(
          result: signed.sig,
          id: s.id,
          event: jsonEncode(signed.toJson()),
        );
      case Nip55Method.nip44Encrypt:
        return Nip55Result(
          result: encryptNip44(
            s.payload,
            conversationKeyNip44(_keys.privateKey, s.pubkey!),
          ),
          id: s.id,
        );
      case Nip55Method.nip44Decrypt:
        return Nip55Result(
          result: decryptNip44(
            s.payload,
            conversationKeyNip44(_keys.privateKey, s.pubkey!),
          ),
          id: s.id,
        );
      case Nip55Method.nip04Encrypt || Nip55Method.nip04Decrypt:
        throw UnsupportedError(
          'NIP-55 nip04: opcional y deprecado, sin AES en Dart '
          'en el proyecto; no se finge',
        );
      case Nip55Method.decryptZapEvent:
        final zap = Nip55Request._jsonObject(s.payload, s.method.name);
        final tags = zap['tags'];
        final anon =
            tags is List &&
            tags.any((t) => t is List && t.isNotEmpty && t[0] == 'anon');
        if (anon) {
          throw UnsupportedError(
            'NIP-55 decrypt_zap_event: el tag anon va cifrado '
            'NIP-04 y no hay AES en Dart en el proyecto',
          );
        }
        // Public zap, no anon: the event already is the
        // decrypted form.
        return Nip55Result(result: s.payload, id: s.id);
    }
  }

  /// Content Resolver cursor columns, or null when the
  /// client should fall back to the Intent (no remembered
  /// permission, or the user is not in this signer).
  Map<String, String?>? serveContentResolver(Nip55Request s) {
    if (s.currentUser != null && s.currentUser != userPubkey) return null;
    if (rememberedRejections.any((p) => p.covers(s))) {
      return {'rejected': 'true'};
    }
    if (!rememberedPermissions.any((p) => p.covers(s))) return null;
    final r = serve(s);
    return {'result': r.result, if (r.event != null) 'event': r.event};
  }
}
