/// /// A Nostr event as defined by NIP-01: serialization, id
/// computation, signing and validation. This is the core
/// data type of the relay; every other module builds on it.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'keys.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'relay_config.dart';
import 'verify.dart';

/// An immutable Nostr event (NIP-01).
///
/// The fields mirror the wire format exactly: [id] and
/// [pubkey] are 64 lowercase hex characters, [sig] is 128,
/// [createdAt] is Unix seconds, and each entry in [tags]
/// is a non-empty list of strings whose first element is
/// the tag name. Use [Event.create] to build and sign a
/// new event, [Event.fromJson] to parse one received
/// from a client, and [validate] to check it end to end.
class Event {
  Event({
    required this.id,
    required this.pubkey,
    required this.createdAt,
    required this.kind,
    required this.tags,
    required this.content,
    required this.sig,
  });

  /// SHA-256 of the NIP-01 serialization, lowercase hex.
  final String id;

  /// Author's x-only public key, lowercase hex.
  final String pubkey;

  /// Creation time in Unix seconds (`created_at` on the wire).
  final int createdAt;

  /// Event kind; decides how the relay stores and serves it.
  final int kind;

  /// Tag arrays; the first element of each is the tag name.
  final List<List<String>> tags;

  /// Free-form payload; its meaning depends on [kind].
  final String content;

  /// BIP-340 Schnorr signature over [id], lowercase hex.
  final String sig;

  Set<String>? _nombresTags;

  /// Names of the tags present, built once per event and
  /// cached, so validators can bail out without scanning
  /// the whole tag list.
  ///
  /// The "wherever it appears" validators (zap, goal,
  /// client, imeta, i/k, t/r, emoji, content-warning, L/l,
  /// `-`, expiration) used to run on every EVENT scanning
  /// the whole list even when their tag was absent: ~12
  /// full passes per event on the main thread, 185 µs at
  /// the 2,000-tag cap (banco/bench_cadena_validacion.dart).
  /// With the set built once, each validator bails out
  /// immediately if its tag is absent; the event is
  /// immutable in practice (nobody mutates `tags` after
  /// creating it).
  Set<String> get tagNames {
    var nombres = _nombresTags;
    if (nombres != null) return nombres;
    nombres = <String>{};
    // Skip consecutive repeats: an event with 2,000 `e`
    // tags does not pay 2,000 set insertions.
    String? anterior;
    for (final t in tags) {
      if (t.isEmpty || t[0] == anterior) continue;
      anterior = t[0];
      nombres.add(t[0]);
    }
    return _nombresTags = nombres;
  }

  /// Whether any tag is named [nombre]. Answered from the
  /// cached [tagNames] set, without scanning [tags].
  bool hasTag(String nombre) => tagNames.contains(nombre);

  /// The event as a JSON-ready map, in NIP-01 wire format.
  Map<String, dynamic> toJson() => {
        'id': id,
        'pubkey': pubkey,
        'created_at': createdAt,
        'kind': kind,
        'tags': tags,
        'content': content,
        'sig': sig,
      };

  /// The event as UTF-8 JSON bytes, byte for byte
  /// `utf8.encode(jsonEncode(toJson()))`, written straight
  /// into a byte buffer ([_ByteSerializer.jsonString])
  /// instead of building the map, the JSON string and then
  /// re-scanning it with `utf8.encode`. Live broadcast pays
  /// this once per event with at least one matching
  /// subscription (broadcast.dart). Measured AOT with
  /// alternating rounds (.tmp/bench_broadcast_lib.dart):
  /// first `bytesFor` for a 3-tag note went ~7.9 -> ~2.8 µs,
  /// 10 KB ~71 -> ~34 µs, unicode ~6.0 -> ~2.3 µs and
  /// escapes ~6.8 -> ~2.2 µs. The JSON escaping matches
  /// `jsonEncode` exactly, including `\u00XX` for controls
  /// without a short escape and `\udXXX` for a lone
  /// surrogate (test in test/broadcast_test.dart).
  Uint8List toJsonBytes() {
    var capacity = 256 + content.length;
    for (final t in tags) {
      for (final v in t) {
        capacity += v.length + 4;
      }
    }
    final s = _ByteSerializer(capacity);
    s.ascii('{"id":');
    s.jsonString(id);
    s.ascii(',"pubkey":');
    s.jsonString(pubkey);
    s.ascii(',"created_at":');
    s.integer(createdAt);
    s.ascii(',"kind":');
    s.integer(kind);
    s.ascii(',"tags":[');
    for (var i = 0; i < tags.length; i++) {
      if (i > 0) s.byte(0x2c); // ,
      s.byte(0x5b); // [
      final t = tags[i];
      for (var j = 0; j < t.length; j++) {
        if (j > 0) s.byte(0x2c);
        s.jsonString(t[j]);
      }
      s.byte(0x5d); // ]
    }
    s.ascii('],"content":');
    s.jsonString(content);
    s.ascii(',"sig":');
    s.jsonString(sig);
    s.byte(0x7d); // }
    return s.bytes;
  }

  /// The tags as a JSON string, byte for byte
  /// `jsonEncode(tags)`, written into a byte buffer
  /// ([_ByteSerializer.jsonString]) and decoded back
  /// instead of walking the nested lists with the generic
  /// encoder. Storing an event pays this once per save
  /// (sqlite_storage.dart). Measured AOT with alternating
  /// rounds (.tmp/bench_tagsjson_lib.dart): a 3-tag note
  /// went ~2.03 -> ~1.06 µs, 20 tags ~11.9 -> ~6.4 µs and
  /// escapes ~2.03 -> ~0.68 µs; a StringBuffer version and
  /// `String.fromCharCodes` were both slower. The escaping
  /// matches `jsonEncode` exactly, lone surrogates
  /// included (test in test/broadcast_test.dart).
  String tagsJson() {
    var capacity = 2;
    for (final t in tags) {
      for (final v in t) {
        capacity += v.length + 4;
      }
    }
    final s = _ByteSerializer(capacity);
    s.byte(0x5b); // [
    for (var i = 0; i < tags.length; i++) {
      if (i > 0) s.byte(0x2c); // ,
      s.byte(0x5b);
      final t = tags[i];
      for (var j = 0; j < t.length; j++) {
        if (j > 0) s.byte(0x2c);
        s.jsonString(t[j]);
      }
      s.byte(0x5d); // ]
    }
    s.byte(0x5d);
    return utf8.decode(s.bytes);
  }

  /// Parses an event from decoded JSON. Returns `null`
  /// instead of throwing when the shape is wrong; call
  /// [validate] afterwards to check id and signature.
  ///
  /// The tag lists are copied into pre-sized growable
  /// lists instead of nested collection-fors: the
  /// collection-for grows each list by appends, paying
  /// capacity checks and reallocations per value. This
  /// runs for every EVENT, AUTH and embedded event on
  /// the main thread; measured AOT with alternating
  /// rounds (.tmp/bench_fromjson_lib.dart), a typical
  /// 3-tag event went ~0.43 -> ~0.28 µs, 20 tags
  /// ~2.22 -> ~1.13 µs and 200 tags ~19.43 -> ~10.09 µs.
  /// The copies stay growable and independent of the
  /// source lists, exactly as before.
  static Event? fromJson(dynamic j) {
    if (j is! Map) return null;
    try {
      final id = j['id'] as String;
      final pubkey = j['pubkey'] as String;
      final createdAt = j['created_at'] as int;
      final kind = j['kind'] as int;
      final rawTags = j['tags'] as List;
      final tags =
          List<List<String>>.filled(rawTags.length, const [], growable: true);
      for (var i = 0; i < rawTags.length; i++) {
        final t = rawTags[i] as List;
        final copia = List<String>.filled(t.length, '', growable: true);
        for (var k = 0; k < t.length; k++) {
          copia[k] = t[k] as String;
        }
        tags[i] = copia;
      }
      return Event(
        id: id,
        pubkey: pubkey,
        createdAt: createdAt,
        kind: kind,
        tags: tags,
        content: j['content'] as String,
        sig: j['sig'] as String,
      );
    } catch (_) {
      return null;
    }
  }

  /// Exact NIP-01 escaping: only \n \" \\ \r \t \b \f; every
  /// other character goes verbatim (jsonEncode would escape
  /// controls as \u0001 and yield a different id than other
  /// implementations).
  ///
  /// Fast path: with no special characters, only the quotes
  /// are added; with some, native `replaceAll` escapes (the
  /// backslash first, so it does not re-escape the ones the
  /// other replacements introduce; controls without a
  /// NIP-01 escape, such as \u0001, stay verbatim as
  /// before). Walking rune by rune with StringBuffer on the
  /// main thread cost, measured with
  /// banco/bench_serializar.dart (alternating rounds,
  /// median): short note 3.6 µs, 10 KB article 155 µs and
  /// 100 KB content 1.46 ms per event in
  /// validateWithoutSignature; with this, 1.6 µs / 16 µs /
  /// 136 µs.
  /// Writes [s] quoted and escaped into [b]. Writing
  /// straight into the serialization buffer instead of
  /// returning a quoted copy per field and joining the
  /// pieces with `map`/`join` (an intermediate string per
  /// tag value, per tag and for the whole tag list) took
  /// a typical note's [serialize] from ~3.8 to ~2.7 µs
  /// and [computeId] from ~8.7 to ~7.5 µs, measured AOT
  /// with alternating rounds (.tmp/bench_ser2.dart).
  static void _escaparEn(StringBuffer b, String s) {
    var especial = false;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x20 || c == 0x22 || c == 0x5C) {
        especial = true;
        break;
      }
    }
    b.write('"');
    if (!especial) {
      b.write(s);
    } else {
      b.write(s
          .replaceAll(r'\', r'\\')
          .replaceAll('"', r'\"')
          .replaceAll('\n', r'\n')
          .replaceAll('\r', r'\r')
          .replaceAll('\t', r'\t')
          .replaceAll('\b', r'\b')
          .replaceAll('\f', r'\f'));
    }
    b.write('"');
  }

  /// The exact NIP-01 serialization that gets hashed into
  /// the event id: a JSON array starting with `0`, using
  /// the minimal escaping NIP-01 mandates.
  static String serialize(String pubkey, int createdAt, int kind,
      List<List<String>> tags, String content) {
    final b = StringBuffer('[0,');
    _escaparEn(b, pubkey);
    b.write(',$createdAt,$kind,[');
    for (var i = 0; i < tags.length; i++) {
      if (i > 0) b.write(',');
      b.write('[');
      final t = tags[i];
      for (var j = 0; j < t.length; j++) {
        if (j > 0) b.write(',');
        _escaparEn(b, t[j]);
      }
      b.write(']');
    }
    b.write('],');
    _escaparEn(b, content);
    b.write(']');
    return b.toString();
  }

  /// Computes the event id for the given fields: SHA-256
  /// of [serialize], as lowercase hex.
  ///
  /// The serialization is written straight into a byte
  /// buffer ([_ByteSerializer]) instead of building the
  /// string and re-scanning it with `utf8.encode`: that
  /// pair cost more than the hash itself on a typical
  /// note. Measured AOT with alternating rounds
  /// (.tmp/bench_computeid_lib.dart): a 3-tag note went
  /// ~7.05 -> ~4.76 µs, no tags ~2.90 -> ~2.02 µs, 10 KB
  /// ~166 -> ~130 µs, unicode ~3.26 -> ~2.16 µs and
  /// escapes ~5.31 -> ~2.88 µs. The bytes are exactly
  /// `utf8.encode(serialize(...))`, including the NIP-01
  /// escapes, verbatim controls and U+FFFD for a lone
  /// surrogate (test in test/nip01_test.dart).
  static String computeId(String pubkey, int createdAt, int kind,
      List<List<String>> tags, String content) {
    var capacity = 96 + content.length;
    for (final t in tags) {
      for (final v in t) {
        capacity += v.length + 4;
      }
    }
    final s = _ByteSerializer(capacity);
    s.ascii('[0,');
    s.string(pubkey);
    s.byte(0x2c); // ,
    s.integer(createdAt);
    s.byte(0x2c);
    s.integer(kind);
    s.ascii(',[');
    for (var i = 0; i < tags.length; i++) {
      if (i > 0) s.byte(0x2c);
      s.byte(0x5b); // [
      final t = tags[i];
      for (var j = 0; j < t.length; j++) {
        if (j > 0) s.byte(0x2c);
        s.string(t[j]);
      }
      s.byte(0x5d); // ]
    }
    s.ascii('],');
    s.string(content);
    s.byte(0x5d);
    return sha256.convert(s.bytes).toString();
  }

  /// Builds a new event signed with [keys]: fills in the
  /// current time unless [createdAt] is given, computes
  /// the id, and Schnorr-signs it. See
  /// `example/nip01/kind1.dart` for a runnable kind 1 note.
  factory Event.create(
    NostrKeys keys, {
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) {
    final ts = createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final id = computeId(keys.publicKey, ts, kind, tags, content);
    final sig = keys.sign(hexToBytes(id));
    return Event(
      id: id,
      pubkey: keys.publicKey,
      createdAt: ts,
      kind: kind,
      tags: tags,
      content: content,
      sig: sig,
    );
  }

  /// Ephemeral kind (20000-29999): relayed, never stored.
  bool get isEphemeral => kind >= 20000 && kind < 30000;

  /// Replaceable kind (0, 3, 10000-19999): only the newest
  /// event per author and kind is kept.
  bool get isReplaceable =>
      kind == 0 || kind == 3 || (kind >= 10000 && kind < 20000);

  /// Addressable kind (30000-39999): only the newest event
  /// per author, kind and `d` tag ([dIdentifier]) is kept.
  bool get isAddressable => kind >= 30000 && kind < 40000;

  /// Value of the first `d` tag, or `''` when there is
  /// none. Together with [pubkey] and [kind] it addresses
  /// an addressable event (see [isAddressable]).
  String get dIdentifier {
    for (final t in tags) {
      if (t.length >= 2 && t[0] == 'd') return t[1];
    }
    return '';
  }

  /// Cheap validation only: field formats, ranges, tag
  /// shape and that [id] matches the hash of the other
  /// fields. Returns `null` when valid, otherwise a
  /// human-readable reason starting with `invalid:`. The
  /// signature is NOT checked here; see [validate]. That is
  /// the expensive part (Schnorr), and the EVENT handler
  /// sends it to the isolate pool (verification_pool.dart).
  String? validateWithoutSignature() {
    // No RegExp: one would be created per call and this
    // runs for every EVENT on the main thread (see hex.dart).
    if (!isLowercaseHex(id, 64) ||
        !isLowercaseHex(pubkey, 64) ||
        !isLowercaseHex(sig, 128)) {
      return 'invalid: id/pubkey/sig no son hex minúscula';
    }
    if (kind < 0 || kind > 65535 || createdAt < 0) {
      return 'invalid: kind o created_at fuera de rango';
    }
    // NIP-01: each tag is an array of one or more strings.
    if (tags.any((t) => t.isEmpty)) {
      return 'invalid: tag vacío, debe tener al menos el nombre';
    }
    final esperado = computeId(pubkey, createdAt, kind, tags, content);
    if (esperado != id) return 'invalid: id no coincide con el hash';
    return null;
  }

  /// Result of verifying the signature by id+sig, bounded
  /// like the point cache in verify.dart (when full it
  /// is emptied whole). Only consulted after
  /// [validateWithoutSignature]: the id is already the hash
  /// of pubkey/created_at/kind/tags/content, so the same
  /// id+sig is exactly the same verification — tampered
  /// content with the same id fails the hash before getting
  /// here, and a different sig is a different key. Needed
  /// because embedded events (NIP-18 repost, NIP-57 zap
  /// request, NIP-90 DVM job request, NIP-72 approval) are
  /// validated on the main thread on every publication
  /// carrying them: the exact duplicate of a repost skipped
  /// the outer signature but re-verified the embedded one
  /// (~1.7 ms synchronous), and re-publishing it yielded
  /// 692 duplicates/s against ~4,340/s for the kind 1
  /// duplicate (banco/bench_embebido.py). With the cache,
  /// repeating the same embedded event pays only the id
  /// hash.
  // Own budget: half of [cache] verification_mb in
  // relay.toml, LRU eviction by bytes (id:sig key +
  // overhead).
  static final _firmasVerificadas = CacheLruBytes<String, bool>(
    byteBudget: RelayConfig.current.signatureBytes,
    estimateBytes: (clave, _) => clave.length + 64,
  );

  /// The cached result of verifying [sig] over [id], or null
  /// if that pair was never verified. The EVENT handler uses
  /// it to send an embedded event's signature to the isolate
  /// pool only when it is missing
  /// (handlers/secondary_signatures.dart): without it, varying
  /// the embedded signature in every EVENT forced the
  /// synchronous Schnorr check of [validate] on the main
  /// thread.
  static bool? signatureInCache(String id, String sig) =>
      _firmasVerificadas['$id:$sig'];

  /// Stores in the cache the result of verifying [sig] over
  /// [id] computed on another isolate (the pool), so
  /// [validate] finds it instead of re-verifying
  /// synchronously. Only valid after
  /// [validateWithoutSignature] on the owning event: the id
  /// must be the hash of its fields, as in [validate].
  static void storeSignatureInCache(String id, String sig, bool verifica) =>
      _firmasVerificadas.save('$id:$sig', verifica);

  /// Full validation: [validateWithoutSignature] plus BIP-340
  /// Schnorr signature verification (with an LRU cache,
  /// so re-validating the same event is cheap). Returns
  /// `null` when valid, otherwise the rejection reason. The
  /// signature is verified here, in the calling isolate
  /// (AUTH, RPC, embedded repost, tests).
  String? validate() {
    final motivo = validateWithoutSignature();
    if (motivo != null) return motivo;
    final clave = '$id:$sig';
    var verifica = _firmasVerificadas[clave];
    if (verifica == null) {
      verifica = verifySignature(pubkey, hexToBytes(id), sig);
      _firmasVerificadas.save(clave, verifica);
    }
    if (!verifica) {
      return 'invalid: firma Schnorr no verifica';
    }
    return null;
  }
}

/// The UTF-8 JSON bytes of a flat wire [message] (strings,
/// bools, ints, null and nested lists of those: OK, EOSE,
/// NOTICE, CLOSED, AUTH, NEG-MSG/ERR), byte for byte
/// `utf8.encode(jsonEncode(message))`, written straight into
/// a byte buffer instead of building the JSON string and
/// re-scanning it with `utf8.encode`. Returns `null` when
/// the message carries anything else (the map of COUNT or
/// EVENT, a double, a deeply nested list), so the caller
/// falls back to `jsonEncode` with exactly its old
/// behavior, errors included. Session.send pays this once
/// per control reply; measured AOT with alternating rounds
/// (.tmp/bench_send1356_lib.dart): an OK went ~1.43 ->
/// ~0.42 µs, EOSE ~0.64 -> ~0.15 µs, EOSE with hints
/// ~0.96 -> ~0.20 µs and a 4 KB NEG-MSG ~26.3 ->
/// ~11.5 µs. A capacity pre-scan over the elements was
/// measured and
/// discarded: it cost more than the fixed 160-byte buffer
/// (which covers the usual control replies; longer ones
/// grow it). The escaping matches `jsonEncode` exactly,
/// lone surrogates included (test in
/// test/broadcast_test.dart).
Uint8List? jsonArrayBytes(List<dynamic> message) {
  // COUNT and EVENT carry their map as the last element:
  // bail out before writing anything, so the fallback does
  // not pay for a half-written buffer.
  if (message.isNotEmpty && message.last is Map) return null;
  final s = _ByteSerializer(160);
  return _writeJsonValue(s, message, 0) ? s.bytes : null;
}

/// Writes [value] as JSON into [s]; false when [value] is
/// not a string, bool, int, null or a list of those within
/// 16 levels (deeper or cyclic input falls back to
/// `jsonEncode`, which reports it as before).
bool _writeJsonValue(_ByteSerializer s, Object? value, int depth) {
  if (value is String) {
    s.jsonString(value);
  } else if (value is bool) {
    s.ascii(value ? 'true' : 'false');
  } else if (value is int) {
    s.integer(value);
  } else if (value == null) {
    s.ascii('null');
  } else if (value is List && depth < 16) {
    s.byte(0x5b); // [
    for (var i = 0; i < value.length; i++) {
      if (i > 0) s.byte(0x2c); // ,
      if (!_writeJsonValue(s, value[i], depth + 1)) return false;
    }
    s.byte(0x5d); // ]
  } else {
    return false;
  }
  return true;
}

/// Growable byte buffer writing the NIP-01 serialization
/// directly as UTF-8, for [Event.computeId]. [string]
/// applies exactly the [Event.serialize] escaping (only
/// \n \" \\ \r \t \b \f; other controls verbatim) and the
/// `utf8.encode` encoding (a lone surrogate becomes
/// U+FFFD), so the result is byte for byte
/// `utf8.encode(Event.serialize(...))` without building
/// the intermediate string.
class _ByteSerializer {
  _ByteSerializer(int capacity) : _out = Uint8List(capacity);

  Uint8List _out;
  int _p = 0;

  /// The bytes written so far, as a view of the buffer.
  Uint8List get bytes => Uint8List.sublistView(_out, 0, _p);

  void _ensure(int extra) {
    if (_p + extra <= _out.length) return;
    var capacity = _out.length * 2;
    while (capacity < _p + extra) {
      capacity *= 2;
    }
    final grown = Uint8List(capacity);
    grown.setRange(0, _p, _out);
    _out = grown;
  }

  void byte(int b) {
    _ensure(1);
    _out[_p++] = b;
  }

  /// Writes [s] verbatim; the caller guarantees ASCII.
  void ascii(String s) {
    _ensure(s.length);
    for (var i = 0; i < s.length; i++) {
      _out[_p++] = s.codeUnitAt(i);
    }
  }

  /// Writes [v] in decimal, as string interpolation would.
  /// Digits come from the remainder so the most negative
  /// int, whose negation overflows, also works.
  void integer(int v) {
    _ensure(20);
    if (v < 0) _out[_p++] = 0x2d; // -
    final start = _p;
    var rest = v;
    do {
      var digit = rest.remainder(10);
      if (digit < 0) digit = -digit;
      _out[_p++] = 0x30 + digit;
      rest ~/= 10;
    } while (rest != 0);
    // Digits were written least significant first.
    for (var i = 0; i < (_p - start) ~/ 2; i++) {
      final tmp = _out[start + i];
      _out[start + i] = _out[_p - 1 - i];
      _out[_p - 1 - i] = tmp;
    }
  }

  /// Writes [s] quoted, NIP-01-escaped and UTF-8-encoded.
  /// Capacity for the worst case (3 bytes per code unit:
  /// a BMP character, or 2 for an escape) is ensured up
  /// front, so the loop needs no bounds checks of its own.
  void string(String s) {
    _ensure(s.length * 3 + 2);
    final out = _out;
    var q = _p;
    out[q++] = 0x22; // "
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c >= 0x20 && c < 0x80 && c != 0x22 && c != 0x5c) {
        out[q++] = c;
      } else if (c == 0x22 || c == 0x5c) {
        out[q++] = 0x5c; // backslash
        out[q++] = c;
      } else if (c < 0x20) {
        final escape = switch (c) {
          0x0a => 0x6e, // n
          0x0d => 0x72, // r
          0x09 => 0x74, // t
          0x08 => 0x62, // b
          0x0c => 0x66, // f
          _ => 0,
        };
        if (escape != 0) {
          out[q++] = 0x5c;
          out[q++] = escape;
        } else {
          out[q++] = c;
        }
      } else {
        var cp = c;
        if (c >= 0xd800 && c <= 0xdbff) {
          final d = i + 1 < s.length ? s.codeUnitAt(i + 1) : 0;
          if (d >= 0xdc00 && d <= 0xdfff) {
            cp = 0x10000 + ((c & 0x3ff) << 10) + (d & 0x3ff);
            i++;
          } else {
            cp = 0xfffd;
          }
        } else if (c >= 0xdc00 && c <= 0xdfff) {
          cp = 0xfffd;
        }
        if (cp < 0x800) {
          out[q++] = 0xc0 | (cp >> 6);
          out[q++] = 0x80 | (cp & 0x3f);
        } else if (cp < 0x10000) {
          out[q++] = 0xe0 | (cp >> 12);
          out[q++] = 0x80 | ((cp >> 6) & 0x3f);
          out[q++] = 0x80 | (cp & 0x3f);
        } else {
          out[q++] = 0xf0 | (cp >> 18);
          out[q++] = 0x80 | ((cp >> 12) & 0x3f);
          out[q++] = 0x80 | ((cp >> 6) & 0x3f);
          out[q++] = 0x80 | (cp & 0x3f);
        }
      }
    }
    out[q++] = 0x22;
    _p = q;
  }

  static const _hexDigits = '0123456789abcdef';

  /// Writes [s] quoted with the exact escaping of
  /// `jsonEncode` and UTF-8-encoded, for
  /// [Event.toJsonBytes]: like [string], but a control
  /// without a short escape becomes `\u00XX` and a lone
  /// surrogate `\udXXX` (both lowercase hex), where the
  /// NIP-01 serialization keeps the control verbatim and
  /// `utf8.encode` would turn the surrogate into U+FFFD.
  /// Capacity for the worst case (6 bytes per code unit:
  /// a `\uXXXX` escape) is ensured up front.
  void jsonString(String s) {
    _ensure(s.length * 6 + 2);
    final out = _out;
    var q = _p;
    out[q++] = 0x22; // "
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c >= 0x20 && c < 0x80 && c != 0x22 && c != 0x5c) {
        out[q++] = c;
      } else if (c == 0x22 || c == 0x5c) {
        out[q++] = 0x5c; // backslash
        out[q++] = c;
      } else if (c < 0x20) {
        final escape = switch (c) {
          0x0a => 0x6e, // n
          0x0d => 0x72, // r
          0x09 => 0x74, // t
          0x08 => 0x62, // b
          0x0c => 0x66, // f
          _ => 0,
        };
        if (escape != 0) {
          out[q++] = 0x5c;
          out[q++] = escape;
        } else {
          out[q++] = 0x5c;
          out[q++] = 0x75; // u
          out[q++] = 0x30; // 0
          out[q++] = 0x30;
          out[q++] = _hexDigits.codeUnitAt(c >> 4);
          out[q++] = _hexDigits.codeUnitAt(c & 0xf);
        }
      } else {
        var cp = c;
        if (c >= 0xd800 && c <= 0xdbff) {
          final d = i + 1 < s.length ? s.codeUnitAt(i + 1) : 0;
          if (d >= 0xdc00 && d <= 0xdfff) {
            cp = 0x10000 + ((c & 0x3ff) << 10) + (d & 0x3ff);
            i++;
          } else {
            q = _unicodeEscape(out, q, c);
            continue;
          }
        } else if (c >= 0xdc00 && c <= 0xdfff) {
          q = _unicodeEscape(out, q, c);
          continue;
        }
        if (cp < 0x800) {
          out[q++] = 0xc0 | (cp >> 6);
          out[q++] = 0x80 | (cp & 0x3f);
        } else if (cp < 0x10000) {
          out[q++] = 0xe0 | (cp >> 12);
          out[q++] = 0x80 | ((cp >> 6) & 0x3f);
          out[q++] = 0x80 | (cp & 0x3f);
        } else {
          out[q++] = 0xf0 | (cp >> 18);
          out[q++] = 0x80 | ((cp >> 12) & 0x3f);
          out[q++] = 0x80 | ((cp >> 6) & 0x3f);
          out[q++] = 0x80 | (cp & 0x3f);
        }
      }
    }
    out[q++] = 0x22;
    _p = q;
  }

  /// Writes `\uXXXX` (lowercase hex) for code unit [c] at
  /// [q] and returns the position after it.
  static int _unicodeEscape(Uint8List out, int q, int c) {
    out[q++] = 0x5c; // backslash
    out[q++] = 0x75; // u
    out[q++] = _hexDigits.codeUnitAt((c >> 12) & 0xf);
    out[q++] = _hexDigits.codeUnitAt((c >> 8) & 0xf);
    out[q++] = _hexDigits.codeUnitAt((c >> 4) & 0xf);
    out[q++] = _hexDigits.codeUnitAt(c & 0xf);
    return q;
  }
}
