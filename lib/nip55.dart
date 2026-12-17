/// NIP-55: firmante Android. Es protocolo cliente↔firmante en
/// el mismo dispositivo, no del relay: el cliente nunca maneja
/// la privada, el firmante (app Android) aprueba o rechaza cada
/// pedido. Tres transportes con el mismo significado: Intents
/// (`nostrsigner:<payload>` + extras), Content Resolver
/// (`content://<package>.<TYPE>`, solo permisos recordados, en
/// segundo plano) y web (`nostrsigner:` URL con callbackUrl o
/// portapapeles). Todas las pubkeys van en hex.
///
/// Acá eso es el modelo validado de solicitud/resultado, los
/// constructores/parsers de cada transporte y un firmante local
/// ([FirmanteAndroidLocal]) sobre las claves del proyecto:
/// firma BIP-340 y nip44 con el cifrado NIP-44 v2 ya probado.
/// nip04 y el `anon` de decrypt_zap_event (cifrado NIP-04) no
/// se fingen: sin AES en Dart en el proyecto lanzan
/// [UnsupportedError], igual que la ventana NIP-07 deja nip04
/// ausente. El relay no participa: recibe el evento ya firmado
/// por WebSocket y nunca ve la privada.
///
/// In English: NIP-55 is the Android signer protocol between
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
/// ([FirmanteAndroidLocal]) over this project's keys: BIP-340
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
import 'nip07.dart' show EventoSinFirmar;
import 'nip44.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _package = RegExp(r'^[a-zA-Z][\w]*(\.[a-zA-Z][\w]*)+$');

/// Métodos de la tabla de la spec, con su nombre en el cable.
/// The methods from the spec table, with their wire name.
enum MetodoNip55 {
  getPublicKey('get_public_key'),
  signEvent('sign_event'),
  nip04Encrypt('nip04_encrypt'),
  nip44Encrypt('nip44_encrypt'),
  nip04Decrypt('nip04_decrypt'),
  nip44Decrypt('nip44_decrypt'),
  decryptZapEvent('decrypt_zap_event');

  /// Creates a method with its wire [nombre].
  const MetodoNip55(this.nombre);

  /// Wire name, for example `sign_event`.
  final String nombre;

  /// Tipo del Content Resolver: `content://<package>.SIGN_EVENT`.
  /// Content Resolver type: `content://<package>.SIGN_EVENT`.
  String get tipoContentResolver => nombre.toUpperCase();

  /// Whether this is an encrypt/decrypt method, which needs
  /// the other party's pubkey.
  bool get esCifrado =>
      this == nip04Encrypt ||
      this == nip44Encrypt ||
      this == nip04Decrypt ||
      this == nip44Decrypt;

  /// Parses a wire name; unknown names throw [FormatException].
  static MetodoNip55 desdeNombre(String nombre) {
    for (final m in values) {
      if (m.nombre == nombre) return m;
    }
    throw FormatException('NIP-55: método desconocido: $nombre');
  }
}

/// Permiso que el cliente puede pedir pre-autorizar junto a
/// `get_public_key`: `{type, kind?}`; el kind solo tiene
/// sentido para sign_event, en otro método es error.
/// A permission the client may ask to pre-authorize together
/// with `get_public_key`: `{type, kind?}`. The kind only
/// makes sense for sign_event; on any other method it is an
/// error.
class PermisoNip55 {
  /// Creates a permission for [metodo], optionally limited
  /// to one event [kind] (sign_event only, 0..65535).
  PermisoNip55(this.metodo, {this.kind}) {
    if (kind != null && metodo != MetodoNip55.signEvent) {
      throw ArgumentError.value(
          kind, 'kind', 'solo sign_event lleva kind en el permiso');
    }
    if (kind != null && (kind! < 0 || kind! > 65535)) {
      throw ArgumentError.value(kind, 'kind', 'fuera de 0..65535');
    }
  }

  /// Method this permission covers.
  /// Requested method.
  final MetodoNip55 metodo;

  /// Event kind it is limited to, or null for every kind.
  final int? kind;

  /// JSON form sent in the `permissions` extra.
  Map<String, dynamic> toJson() => {
        'type': metodo.nombre,
        if (kind != null) 'kind': kind,
      };

  /// Parses the `{type, kind?}` JSON form.
  factory PermisoNip55.fromJson(dynamic j) {
    if (j is! Map || j['type'] is! String) {
      throw const FormatException('permiso NIP-55: {type, kind?}');
    }
    final kind = j['kind'];
    if (kind != null && kind is! int) {
      throw const FormatException('permiso NIP-55: kind entero');
    }
    return PermisoNip55(MetodoNip55.desdeNombre(j['type'] as String),
        kind: kind as int?);
  }

  /// ¿Este permiso recordado cubre la solicitud? sign_event con
  /// kind solo cubre ese kind; sin kind cubre todos.
  /// Whether this remembered permission covers a request:
  /// sign_event with a kind covers only that kind; without
  /// a kind it covers all of them.
  bool cubre(SolicitudNip55 s) =>
      metodo == s.metodo && (kind == null || kind == s.kindEvento);

  @override
  bool operator ==(Object other) =>
      other is PermisoNip55 && other.metodo == metodo && other.kind == kind;

  @override
  int get hashCode => Object.hash(metodo, kind);
}

/// Solicitud validada según la tabla de métodos: payload vacío
/// en get_public_key (con permissions opcionales), evento JSON
/// en sign_event/decrypt_zap_event, texto en cifrar/descifrar
/// (con pubkey de la otra parte obligatoria). current_user e
/// id opcionales; pubkeys siempre hex64.
/// A request validated against the method table: empty
/// payload for get_public_key (with optional permissions),
/// event JSON for sign_event/decrypt_zap_event, and text for
/// encrypt/decrypt (with the other party's pubkey required).
/// current_user and id are optional; pubkeys are always
/// 64-character hex.
class SolicitudNip55 {
  /// Creates and validates a request for [metodo].
  SolicitudNip55({
    required this.metodo,
    this.payload = '',
    this.pubkey,
    this.currentUser,
    this.id,
    this.permissions = const [],
  }) {
    if (metodo == MetodoNip55.getPublicKey && payload.isNotEmpty) {
      throw ArgumentError.value(
          payload, 'payload', 'get_public_key lleva payload vacío');
    }
    if (permissions.isNotEmpty && metodo != MetodoNip55.getPublicKey) {
      throw ArgumentError.value(
          permissions, 'permissions', 'solo get_public_key lleva permissions');
    }
    if (metodo.esCifrado && (pubkey == null || !_hex64.hasMatch(pubkey!))) {
      throw ArgumentError.value(
          pubkey, 'pubkey', 'cifrar/descifrar exige pubkey hex64');
    }
    if (!metodo.esCifrado && pubkey != null) {
      throw ArgumentError.value(
          pubkey, 'pubkey', 'este método no lleva pubkey');
    }
    if (currentUser != null && !_hex64.hasMatch(currentUser!)) {
      throw ArgumentError.value(currentUser, 'currentUser', 'pubkey hex64');
    }
    if (metodo == MetodoNip55.signEvent ||
        metodo == MetodoNip55.decryptZapEvent) {
      // El payload es el JSON del evento: debe parsear como
      // objeto; sign_event además con los campos firmables.
      final j = _jsonObjeto(payload, metodo.nombre);
      if (metodo == MetodoNip55.signEvent) EventoSinFirmar.fromJson(j);
    }
  }

  final MetodoNip55 metodo;

  /// Payload: empty, event JSON, or text, per method.
  final String payload;

  /// Other party's pubkey; encrypt/decrypt only.
  final String? pubkey;

  /// Expected signer user pubkey, when known.
  final String? currentUser;

  /// Client-chosen id echoed back in the result.
  /// Id echoed from the request.
  final String? id;

  /// Permissions to pre-authorize; get_public_key only.
  final List<PermisoNip55> permissions;

  /// Kind del evento del payload (sign_event), para permisos.
  /// Kind of the payload event (sign_event), for permissions.
  int? get kindEvento {
    if (metodo != MetodoNip55.signEvent) return null;
    return (_jsonObjeto(payload, metodo.nombre))['kind'] as int?;
  }

  static Map<String, dynamic> _jsonObjeto(String payload, String metodo) {
    final dynamic j;
    try {
      j = jsonDecode(payload);
    } on FormatException {
      throw FormatException('NIP-55 $metodo: payload no es JSON');
    }
    if (j is! Map<String, dynamic>) {
      throw FormatException('NIP-55 $metodo: payload no es un objeto');
    }
    return j;
  }
}

/// Resultado del firmante: `result` (pubkey, firma, cifrado o
/// claro), `id` eco de la solicitud, `event` firmado solo en
/// sign_event, `package` solo en get_public_key, `rejected`
/// cuando el usuario rechazó (con RESULT_OK; un resultCode
/// distinto es fallo del firmante, no rechazo).
/// The signer's result: `result` (pubkey, signature,
/// ciphertext or plaintext), `id` echoing the request,
/// signed `event` only for sign_event, `package` only for
/// get_public_key, and `rejected` when the user rejected it
/// (with RESULT_OK; a different resultCode is a signer
/// failure, not a rejection).
class ResultadoNip55 {
  /// Creates a signer result.
  const ResultadoNip55({
    this.result,
    this.id,
    this.event,
    this.package,
    this.rejected = false,
  });

  /// Activity.RESULT_OK de Android.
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

  /// Extras del intent de vuelta, tal como los lee el cliente.
  /// Return-intent extras, exactly as the client reads them.
  Map<String, Object?> aExtras() => {
        if (result != null) 'result': result,
        if (id != null) 'id': id,
        if (event != null) 'event': event,
        if (package != null) 'package': package,
        if (rejected) 'rejected': true,
      };

  /// Lee el intent de vuelta: resultCode != RESULT_OK es fallo
  /// del firmante (StateError), rejected=true es rechazo del
  /// usuario; no se confunden, como manda la spec.
  /// Reads the return intent: a resultCode other than
  /// RESULT_OK is a signer failure ([StateError]), while
  /// rejected=true is a user rejection; the two are not
  /// confused, as the spec requires.
  factory ResultadoNip55.desdeIntent(
      int resultCode, Map<String, Object?> extras) {
    if (resultCode != resultOk) {
      throw StateError('NIP-55: el firmante falló (resultCode $resultCode)');
    }
    String? texto(String clave) {
      final v = extras[clave];
      if (v != null && v is! String) {
        throw FormatException('NIP-55: extra $clave no es string');
      }
      return v as String?;
    }

    return ResultadoNip55(
      result: texto('result'),
      id: texto('id'),
      event: texto('event'),
      package: texto('package'),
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
  factory ResultadoNip55.fromJson(dynamic j) {
    if (j is! Map) {
      throw const FormatException('resultado NIP-55: se espera objeto');
    }
    String? texto(String clave) {
      final v = j[clave];
      if (v != null && v is! String) {
        throw FormatException('NIP-55: $clave no es string');
      }
      return v as String?;
    }

    return ResultadoNip55(
        package: texto('package'), result: texto('result'), id: texto('id'));
  }
}

/// Varios sign_event sin reabrir el firmante: el extra
/// `results` es el JSON de la lista de resultados.
/// Several sign_event calls without reopening the signer:
/// the `results` extra is the JSON list of results.
String codificarResultadosNip55(List<ResultadoNip55> resultados) =>
    jsonEncode([for (final r in resultados) r.toJson()]);

/// Parses the batched `results` JSON list.
List<ResultadoNip55> decodificarResultadosNip55(String json) {
  final dynamic j;
  try {
    j = jsonDecode(json);
  } on FormatException {
    throw const FormatException('NIP-55: results no es JSON');
  }
  if (j is! List) {
    throw const FormatException('NIP-55: results es una lista');
  }
  return [for (final r in j) ResultadoNip55.fromJson(r)];
}

/// Intent listo para lanzar: URI `nostrsigner:<payload>`,
/// package destino (se omite solo en get_public_key, cuando
/// todavía no se conoce el firmante) y extras.
/// An intent ready to launch: `nostrsigner:<payload>` URI,
/// target package (omitted only for get_public_key, when
/// the signer is not known yet), and extras.
({String uri, String? package, Map<String, Object?> extras}) intentNip55(
    SolicitudNip55 s,
    {String? package}) {
  if (package == null && s.metodo != MetodoNip55.getPublicKey) {
    throw ArgumentError.value(package, 'package',
        'solo get_public_key omite el package del firmante');
  }
  if (package != null && !_package.hasMatch(package)) {
    throw ArgumentError.value(package, 'package', 'package Android');
  }
  return (
    uri: 'nostrsigner:${s.payload}',
    package: package,
    extras: {
      'type': s.metodo.nombre,
      if (s.id != null) 'id': s.id,
      if (s.currentUser != null) 'current_user': s.currentUser,
      if (s.pubkey != null) 'pubkey': s.pubkey,
      if (s.permissions.isNotEmpty)
        'permissions': jsonEncode([for (final p in s.permissions) p.toJson()]),
    },
  );
}

/// Consulta al Content Resolver: URI por tipo y selectionArgs
/// en el orden fijo [payload, pubkey, current_user] (vacío lo
/// que no aplica, como en el ejemplo de la spec).
/// A Content Resolver query: URI per type and selectionArgs
/// in the fixed order [payload, pubkey, current_user]
/// (empty where not applicable, as in the spec example).
({String uri, List<String> selectionArgs}) contentResolverNip55(
    SolicitudNip55 s, String package) {
  if (!_package.hasMatch(package)) {
    throw ArgumentError.value(package, 'package', 'package Android');
  }
  return (
    uri: 'content://$package.${s.metodo.tipoContentResolver}',
    selectionArgs: [s.payload, s.pubkey ?? '', s.currentUser ?? ''],
  );
}

/// URL web `nostrsigner:<payload>?type=...`: sin callbackUrl
/// el resultado va al portapapeles. returnType signature|event
/// y compressionType none|gzip solo tienen sentido al firmar.
/// Web URL `nostrsigner:<payload>?type=...`: without a
/// callbackUrl the result goes to the clipboard. returnType
/// signature|event and compressionType none|gzip only make
/// sense when signing.
String urlWebNip55(
  SolicitudNip55 s, {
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
        compressionType, 'compressionType', 'none o gzip');
  }
  final query = {
    'type': s.metodo.nombre,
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

/// Parsea la URL web de vuelta a solicitud + callbackUrl.
/// Parses the web URL back into a request plus callbackUrl.
({
  SolicitudNip55 solicitud,
  String? callbackUrl,
  String? returnType,
  String compressionType
}) parsearUrlWebNip55(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'nostrsigner') {
    throw FormatException('NIP-55: URL no es nostrsigner:', url);
  }
  final q = uri.queryParameters;
  final tipo = q['type'];
  if (tipo == null) {
    throw FormatException('NIP-55: falta type en la URL', url);
  }
  final compression = q['compressionType'] ?? 'none';
  if (compression != 'none' && compression != 'gzip') {
    throw FormatException('NIP-55: compressionType $compression', url);
  }
  return (
    solicitud: SolicitudNip55(
      metodo: MetodoNip55.desdeNombre(tipo),
      payload: Uri.decodeComponent(uri.path),
      pubkey: q['pubkey'],
    ),
    callbackUrl: q['callbackUrl'],
    returnType: q['returnType'],
    compressionType: compression,
  );
}

/// Event devuelto con compressionType=gzip: `"Signer1"` +
/// Base64(gzip(json del evento)), por los límites de largo de
/// intents y URLs.
/// Event returned with compressionType=gzip: `"Signer1"`
/// plus Base64(gzip(event JSON)), because of intent and URL
/// length limits.
String comprimirEventoNip55(String eventoJson) =>
    'Signer1${base64Encode(gzip.encode(utf8.encode(eventoJson)))}';

/// Reverses [comprimirEventoNip55].
String descomprimirEventoNip55(String comprimido) {
  if (!comprimido.startsWith('Signer1')) {
    throw const FormatException('NIP-55: falta el prefijo Signer1');
  }
  try {
    return utf8.decode(
        gzip.decode(base64Decode(comprimido.substring('Signer1'.length))));
  } on FormatException {
    throw const FormatException('NIP-55: gzip/base64 inválido');
  }
}

/// Firmante local de cliente: la privada vive solo acá. Atiende
/// solicitudes ya validadas; [aprobado] simula la decisión del
/// usuario en el Intent (rechazo = rejected, no error). Por
/// Content Resolver solo responde si el permiso está recordado:
/// sin registro o con current_user ajeno devuelve null (el
/// cliente cae al Intent) y con rechazo recordado devuelve la
/// columna rejected (el cliente NO debe caer al Intent).
/// Local client signer: the private key lives only here. It
/// serves already-validated requests; `aprobado` simulates
/// the user's decision in the Intent (rejection is
/// `rejected`, not an error). Over the Content Resolver it
/// only answers when the permission is remembered: with no
/// record, or a foreign current_user, it returns null (the
/// client falls back to the Intent), and with a remembered
/// rejection it returns the rejected column (the client must
/// NOT fall back to the Intent).
class FirmanteAndroidLocal {
  /// Creates a local signer holding the keys, announcing
  /// itself as the Android [package].
  FirmanteAndroidLocal(this._claves, {required this.package}) {
    if (!_package.hasMatch(package)) {
      throw ArgumentError.value(package, 'package', 'package Android');
    }
  }

  final NostrKeys _claves;

  /// Android package name this signer announces.
  final String package;

  /// Permissions remembered for Content Resolver answers.
  final Set<PermisoNip55> permisosRecordados = {};

  /// Rejections remembered for Content Resolver answers.
  final Set<PermisoNip55> rechazosRecordados = {};

  /// This signer's user pubkey, in hex.
  String get userPubkey => _claves.publicKey;

  /// Serves one validated request, as the Intent flow does.
  ResultadoNip55 atender(SolicitudNip55 s, {bool aprobado = true}) {
    if (!aprobado) return ResultadoNip55(id: s.id, rejected: true);
    if (s.currentUser != null && s.currentUser != userPubkey) {
      return ResultadoNip55(id: s.id, rejected: true);
    }
    switch (s.metodo) {
      case MetodoNip55.getPublicKey:
        return ResultadoNip55(result: userPubkey, id: s.id, package: package);
      case MetodoNip55.signEvent:
        final sinFirmar = EventoSinFirmar.fromJson(jsonDecode(s.payload));
        final firmado = Event.create(
          _claves,
          kind: sinFirmar.kind,
          content: sinFirmar.content,
          tags: [for (final t in sinFirmar.tags) List<String>.of(t)],
          createdAt: sinFirmar.createdAt,
        );
        return ResultadoNip55(
            result: firmado.sig, id: s.id, event: jsonEncode(firmado.toJson()));
      case MetodoNip55.nip44Encrypt:
        return ResultadoNip55(
            result: cifrarNip44(
                s.payload, claveConversacionNip44(_claves.privateKey, s.pubkey!)),
            id: s.id);
      case MetodoNip55.nip44Decrypt:
        return ResultadoNip55(
            result: descifrarNip44(
                s.payload, claveConversacionNip44(_claves.privateKey, s.pubkey!)),
            id: s.id);
      case MetodoNip55.nip04Encrypt || MetodoNip55.nip04Decrypt:
        throw UnsupportedError(
            'NIP-55 nip04: opcional y deprecado, sin AES en Dart '
            'en el proyecto; no se finge');
      case MetodoNip55.decryptZapEvent:
        final zap = SolicitudNip55._jsonObjeto(s.payload, s.metodo.nombre);
        final tags = zap['tags'];
        final anon = tags is List &&
            tags.any((t) => t is List && t.isNotEmpty && t[0] == 'anon');
        if (anon) {
          throw UnsupportedError(
              'NIP-55 decrypt_zap_event: el tag anon va cifrado '
              'NIP-04 y no hay AES en Dart en el proyecto');
        }
        // Zap público, sin anon: el evento ya es el descifrado.
        return ResultadoNip55(result: s.payload, id: s.id);
    }
  }

  /// Columnas del cursor del Content Resolver, o null cuando
  /// toca caer al Intent (sin permiso recordado o usuario no
  /// presente en el firmante).
  /// Content Resolver cursor columns, or null when the
  /// client should fall back to the Intent (no remembered
  /// permission, or the user is not in this signer).
  Map<String, String?>? atenderContentResolver(SolicitudNip55 s) {
    if (s.currentUser != null && s.currentUser != userPubkey) return null;
    if (rechazosRecordados.any((p) => p.cubre(s))) {
      return {'rejected': 'true'};
    }
    if (!permisosRecordados.any((p) => p.cubre(s))) return null;
    final r = atender(s);
    return {
      'result': r.result,
      if (r.event != null) 'event': r.event,
    };
  }
}
