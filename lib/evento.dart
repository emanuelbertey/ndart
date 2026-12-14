/// Evento Nostr NIP-01: serialización, id y validación.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'claves.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'config_relay.dart';
import 'verificar.dart';

class Evento {
  Evento({
    required this.id,
    required this.pubkey,
    required this.createdAt,
    required this.kind,
    required this.tags,
    required this.content,
    required this.sig,
  });

  final String id;
  final String pubkey;
  final int createdAt;
  final int kind;
  final List<List<String>> tags;
  final String content;
  final String sig;

  Set<String>? _nombresTags;

  /// Nombres de tag presentes, armados una vez por evento.
  /// Los validadores "donde aparezca" (zap, goal, client,
  /// imeta, i/k, t/r, emoji, content-warning, L/l, `-`,
  /// expiration) corrían por cada EVENT escaneando la lista
  /// entera aunque su tag no estuviera: ~12 pasadas completas
  /// por evento en el hilo principal, 185 µs con el tope de
  /// 2.000 tags (banco/bench_cadena_validacion.dart). Con el
  /// conjunto armado una vez, cada validador sale enseguida
  /// si su tag no está; el evento es inmutable en la práctica
  /// (nadie muta `tags` tras crearlo).
  Set<String> get nombresTags {
    var nombres = _nombresTags;
    if (nombres != null) return nombres;
    nombres = <String>{};
    // Saltar repetidos consecutivos: un evento con 2.000 tags
    // `e` no paga 2.000 inserciones en el conjunto.
    String? anterior;
    for (final t in tags) {
      if (t.isEmpty || t[0] == anterior) continue;
      anterior = t[0];
      nombres.add(t[0]);
    }
    return _nombresTags = nombres;
  }

  bool tieneTag(String nombre) => nombresTags.contains(nombre);

  Map<String, dynamic> aJson() => {
        'id': id,
        'pubkey': pubkey,
        'created_at': createdAt,
        'kind': kind,
        'tags': tags,
        'content': content,
        'sig': sig,
      };

  static Evento? desdeJson(dynamic j) {
    if (j is! Map) return null;
    try {
      return Evento(
        id: j['id'] as String,
        pubkey: j['pubkey'] as String,
        createdAt: j['created_at'] as int,
        kind: j['kind'] as int,
        tags: [
          for (final t in j['tags'] as List)
            [for (final v in t as List) v as String],
        ],
        content: j['content'] as String,
        sig: j['sig'] as String,
      );
    } catch (_) {
      return null;
    }
  }

  /// Escape exacto NIP-01: solo \n \" \\ \r \t \b \f; todo otro
  /// carácter va verbatim (jsonEncode escaparía controles como
  /// \u0001 y daría otro id que el resto de implementaciones).
  ///
  /// Camino rápido: si no hay ningún especial, solo se agregan
  /// las comillas; si los hay, escapa `replaceAll` nativo (la
  /// barra primero, para no re-escapar las que introducen los
  /// demás reemplazos; los controles sin escape NIP-01, como
  /// \u0001, quedan verbatim igual que antes). Recorrer runa por
  /// runa con StringBuffer en el hilo principal costaba, medido
  /// con banco/bench_serializar.dart (rondas alternadas,
  /// mediana): nota corta 3,6 µs, artículo de 10 KB 155 µs y
  /// contenido de 100 KB 1,46 ms por evento en validarSinFirma;
  /// con esto 1,6 µs / 16 µs / 136 µs.
  static String _escapar(String s) {
    var especial = false;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x20 || c == 0x22 || c == 0x5C) {
        especial = true;
        break;
      }
    }
    if (!especial) return '"$s"';
    final escapado = s
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t')
        .replaceAll('\b', r'\b')
        .replaceAll('\f', r'\f');
    return '"$escapado"';
  }

  /// Serialización NIP-01 para calcular el id.
  static String serializar(String pubkey, int createdAt, int kind,
      List<List<String>> tags, String content) {
    final tagsJson =
        tags.map((t) => '[${t.map(_escapar).join(',')}]').join(',');
    return '[0,${_escapar(pubkey)},$createdAt,$kind,'
        '[$tagsJson],${_escapar(content)}]';
  }

  static String calcularId(String pubkey, int createdAt, int kind,
          List<List<String>> tags, String content) =>
      sha256
          .convert(
              utf8.encode(serializar(pubkey, createdAt, kind, tags, content)))
          .toString();

  /// Crea y firma un evento nuevo.
  factory Evento.crear(
    ClavesNostr claves, {
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) {
    final ts = createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final id = calcularId(claves.publica, ts, kind, tags, content);
    final sig = claves.firmar(hexABytes(id));
    return Evento(
      id: id,
      pubkey: claves.publica,
      createdAt: ts,
      kind: kind,
      tags: tags,
      content: content,
      sig: sig,
    );
  }

  bool get esEfimero => kind >= 20000 && kind < 30000;
  bool get esReemplazable =>
      kind == 0 || kind == 3 || (kind >= 10000 && kind < 20000);
  bool get esDireccionable => kind >= 30000 && kind < 40000;

  String get identificadorD {
    for (final t in tags) {
      if (t.length >= 2 && t[0] == 'd') return t[1];
    }
    return '';
  }

  /// null si el formato y el id son válidos; motivo si no. No
  /// verifica la firma: eso es lo caro (Schnorr) y el handler
  /// EVENT lo manda al pool de isolates (pool_verificacion.dart).
  String? validarSinFirma() {
    // Sin RegExp: se crea uno por llamada y esto corre por
    // cada EVENT en el hilo principal (ver hex.dart).
    if (!esHexMinuscula(id, 64) ||
        !esHexMinuscula(pubkey, 64) ||
        !esHexMinuscula(sig, 128)) {
      return 'invalid: id/pubkey/sig no son hex minúscula';
    }
    if (kind < 0 || kind > 65535 || createdAt < 0) {
      return 'invalid: kind o created_at fuera de rango';
    }
    // NIP-01: cada tag es un array de uno o más strings.
    if (tags.any((t) => t.isEmpty)) {
      return 'invalid: tag vacío, debe tener al menos el nombre';
    }
    final esperado = calcularId(pubkey, createdAt, kind, tags, content);
    if (esperado != id) return 'invalid: id no coincide con el hash';
    return null;
  }

  /// Resultado de verificar la firma por id+sig, acotado como
  /// el cache de puntos de verificar.dart (al llenarse se vacía
  /// entero). Solo se consulta tras [validarSinFirma]: el id ya
  /// es el hash de pubkey/created_at/kind/tags/content, así que
  /// mismo id+sig es exactamente la misma verificación — un
  /// contenido tocado con el mismo id cae en el hash antes de
  /// llegar acá, y otra sig es otra clave. Hace falta porque
  /// los eventos embebidos (repost NIP-18, zap request NIP-57,
  /// pedido DVM NIP-90, aprobación NIP-72) se validan en el
  /// hilo principal en cada publicación que los trae: el
  /// duplicado exacto de un repost salteaba la firma de afuera
  /// pero re-verificaba la embebida (~1,7 ms sincrónicos), y
  /// re-publicarlo rendía 692 duplicados/s contra ~4.340/s del
  /// duplicado kind 1 (banco/bench_embebido.py). Con el cache,
  /// repetir el mismo embebido paga solo el hash del id.
  // Presupuesto propio: mitad de [cache] verification_mb en
  // relay.toml, desalojo LRU por bytes (clave id:sig + overhead).
  static final _firmasVerificadas = CacheLruBytes<String, bool>(
    presupuestoBytes: ConfigRelay.actual.bytesFirmas,
    estimarBytes: (clave, _) => clave.length + 64,
  );

  /// null si es válido; motivo si no. Firma verificada acá, en
  /// el isolate que llama (AUTH, RPC, repost embebido, tests).
  String? validar() {
    final motivo = validarSinFirma();
    if (motivo != null) return motivo;
    final clave = '$id:$sig';
    var verifica = _firmasVerificadas[clave];
    if (verifica == null) {
      verifica = verificarFirma(pubkey, hexABytes(id), sig);
      _firmasVerificadas.guardar(clave, verifica);
    }
    if (!verifica) {
      return 'invalid: firma Schnorr no verifica';
    }
    return null;
  }
}
