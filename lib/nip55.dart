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
library;

import 'dart:convert';
import 'dart:io' show gzip;

import 'claves.dart';
import 'evento.dart';
import 'nip07.dart' show EventoSinFirmar;
import 'nip44.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _package = RegExp(r'^[a-zA-Z][\w]*(\.[a-zA-Z][\w]*)+$');

/// Métodos de la tabla de la spec, con su nombre en el cable.
enum MetodoNip55 {
  getPublicKey('get_public_key'),
  signEvent('sign_event'),
  nip04Encrypt('nip04_encrypt'),
  nip44Encrypt('nip44_encrypt'),
  nip04Decrypt('nip04_decrypt'),
  nip44Decrypt('nip44_decrypt'),
  decryptZapEvent('decrypt_zap_event');

  const MetodoNip55(this.nombre);
  final String nombre;

  /// Tipo del Content Resolver: `content://<package>.SIGN_EVENT`.
  String get tipoContentResolver => nombre.toUpperCase();

  bool get esCifrado =>
      this == nip04Encrypt ||
      this == nip44Encrypt ||
      this == nip04Decrypt ||
      this == nip44Decrypt;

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
class PermisoNip55 {
  PermisoNip55(this.metodo, {this.kind}) {
    if (kind != null && metodo != MetodoNip55.signEvent) {
      throw ArgumentError.value(
          kind, 'kind', 'solo sign_event lleva kind en el permiso');
    }
    if (kind != null && (kind! < 0 || kind! > 65535)) {
      throw ArgumentError.value(kind, 'kind', 'fuera de 0..65535');
    }
  }

  final MetodoNip55 metodo;
  final int? kind;

  Map<String, dynamic> aJson() => {
        'type': metodo.nombre,
        if (kind != null) 'kind': kind,
      };

  factory PermisoNip55.desdeJson(dynamic j) {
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
class SolicitudNip55 {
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
      if (metodo == MetodoNip55.signEvent) EventoSinFirmar.desdeJson(j);
    }
  }

  final MetodoNip55 metodo;
  final String payload;
  final String? pubkey;
  final String? currentUser;
  final String? id;
  final List<PermisoNip55> permissions;

  /// Kind del evento del payload (sign_event), para permisos.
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
class ResultadoNip55 {
  const ResultadoNip55({
    this.result,
    this.id,
    this.event,
    this.package,
    this.rejected = false,
  });

  /// Activity.RESULT_OK de Android.
  static const resultOk = -1;

  final String? result;
  final String? id;
  final String? event;
  final String? package;
  final bool rejected;

  /// Extras del intent de vuelta, tal como los lee el cliente.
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

  Map<String, dynamic> aJson() => {
        if (package != null) 'package': package,
        if (result != null) 'result': result,
        if (id != null) 'id': id,
      };

  factory ResultadoNip55.desdeJson(dynamic j) {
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
String codificarResultadosNip55(List<ResultadoNip55> resultados) =>
    jsonEncode([for (final r in resultados) r.aJson()]);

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
  return [for (final r in j) ResultadoNip55.desdeJson(r)];
}

/// Intent listo para lanzar: URI `nostrsigner:<payload>`,
/// package destino (se omite solo en get_public_key, cuando
/// todavía no se conoce el firmante) y extras.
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
        'permissions': jsonEncode([for (final p in s.permissions) p.aJson()]),
    },
  );
}

/// Consulta al Content Resolver: URI por tipo y selectionArgs
/// en el orden fijo [payload, pubkey, current_user] (vacío lo
/// que no aplica, como en el ejemplo de la spec).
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

/// Evento devuelto con compressionType=gzip: `"Signer1"` +
/// Base64(gzip(json del evento)), por los límites de largo de
/// intents y URLs.
String comprimirEventoNip55(String eventoJson) =>
    'Signer1${base64Encode(gzip.encode(utf8.encode(eventoJson)))}';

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
class FirmanteAndroidLocal {
  FirmanteAndroidLocal(this._claves, {required this.package}) {
    if (!_package.hasMatch(package)) {
      throw ArgumentError.value(package, 'package', 'package Android');
    }
  }

  final ClavesNostr _claves;
  final String package;
  final Set<PermisoNip55> permisosRecordados = {};
  final Set<PermisoNip55> rechazosRecordados = {};

  String get userPubkey => _claves.publica;

  ResultadoNip55 atender(SolicitudNip55 s, {bool aprobado = true}) {
    if (!aprobado) return ResultadoNip55(id: s.id, rejected: true);
    if (s.currentUser != null && s.currentUser != userPubkey) {
      return ResultadoNip55(id: s.id, rejected: true);
    }
    switch (s.metodo) {
      case MetodoNip55.getPublicKey:
        return ResultadoNip55(result: userPubkey, id: s.id, package: package);
      case MetodoNip55.signEvent:
        final sinFirmar = EventoSinFirmar.desdeJson(jsonDecode(s.payload));
        final firmado = Evento.crear(
          _claves,
          kind: sinFirmar.kind,
          content: sinFirmar.content,
          tags: [for (final t in sinFirmar.tags) List<String>.of(t)],
          createdAt: sinFirmar.createdAt,
        );
        return ResultadoNip55(
            result: firmado.sig, id: s.id, event: jsonEncode(firmado.aJson()));
      case MetodoNip55.nip44Encrypt:
        return ResultadoNip55(
            result: cifrarNip44(
                s.payload, claveConversacionNip44(_claves.privada, s.pubkey!)),
            id: s.id);
      case MetodoNip55.nip44Decrypt:
        return ResultadoNip55(
            result: descifrarNip44(
                s.payload, claveConversacionNip44(_claves.privada, s.pubkey!)),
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
