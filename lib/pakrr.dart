/// NIP-0A (experimental, draft): PAKRR records for write
/// relays, nostr-protocol/nips PR #2582. A pubkey's write
/// relays are published as `_write` TXT records inside a
/// signed DNS packet (the PAKRR signed packet: public key,
/// BIP-340 signature, microsecond timestamp and a DNS
/// answer packet under 1000 bytes). The packet is signed
/// through a kind 20007 Nostr event used as envelope:
/// no tags, `created_at` = timestamp in seconds, the DNS
/// packet base64 in `content`.
///
/// This relay acts as a local PAKRR gateway while `nip-0a`
/// is enabled in relay.toml (see experimental.dart):
/// `PUT /<npub>` stores a signed packet after verifying
/// it, `GET /<npub>` serves the newest one stored, and a
/// kind 20007 event over WebSocket is validated and stored
/// the same way. It does NOT join the nostrline DHT (that
/// needs UDP and a DHT node; the gateway spec's DHT
/// forwarding is the part left out), so packets live in
/// this relay's SQLite and are served from there.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'event.dart';
import 'hex.dart';
import 'sqlite_prepared.dart';
import 'verify.dart';

/// The signing-envelope kind of a PAKRR packet.
const pakrrKind = 20007;

/// Largest DNS packet a PAKRR packet may carry.
const pakrrMaxDnsBytes = 1000;

/// Largest gateway payload (signature + timestamp + DNS).
const pakrrMaxPayloadBytes = 1072;

/// Most packets kept; beyond this the oldest are dropped
/// so an open gateway cannot grow the database forever.
const pakrrMaxPackets = 10000;

/// One TXT record read from a PAKRR DNS packet.
class PakrrTxtRecord {
  /// Creates a record with its [name], [value] and [ttl].
  const PakrrTxtRecord(this.name, this.value, this.ttl);

  /// Record name relative to the pubkey TLD, e.g. `_write`.
  final String name;

  /// The TXT value (for `_write`, a relay URL).
  final String value;

  /// Time to live in seconds.
  final int ttl;
}

/// Parses the TXT records of a DNS answer packet (the
/// PAKRR `dns-packet`), following name compression
/// pointers. Returns null when the packet is malformed.
List<PakrrTxtRecord>? parsePakrrTxtRecords(List<int> dns) {
  if (dns.length < 12 || dns.length > pakrrMaxDnsBytes) return null;
  int u16(int at) => (dns[at] << 8) | dns[at + 1];
  final questions = u16(4);
  final answers = u16(6);
  final authorities = u16(8);
  final additionals = u16(10);

  // Reads a (possibly compressed) name at [at]; returns the
  // dotted name and the offset right after it in the
  // original stream, or null when malformed.
  (String, int)? readName(int at) {
    final labels = <String>[];
    var pos = at;
    var after = -1;
    var jumps = 0;
    while (true) {
      if (pos >= dns.length) return null;
      final len = dns[pos];
      if (len == 0) {
        if (after < 0) after = pos + 1;
        break;
      }
      if (len & 0xC0 == 0xC0) {
        if (pos + 1 >= dns.length || ++jumps > 16) return null;
        if (after < 0) after = pos + 2;
        pos = ((len & 0x3F) << 8) | dns[pos + 1];
        continue;
      }
      if (len & 0xC0 != 0 || pos + 1 + len > dns.length) return null;
      labels.add(
        ascii.decode(dns.sublist(pos + 1, pos + 1 + len), allowInvalid: true),
      );
      pos += 1 + len;
    }
    return (labels.join('.'), after);
  }

  var pos = 12;
  for (var i = 0; i < questions; i++) {
    final name = readName(pos);
    if (name == null || name.$2 + 4 > dns.length) return null;
    pos = name.$2 + 4;
  }
  final records = <PakrrTxtRecord>[];
  final total = answers + authorities + additionals;
  for (var i = 0; i < total; i++) {
    final name = readName(pos);
    if (name == null || name.$2 + 10 > dns.length) return null;
    pos = name.$2;
    final type = u16(pos);
    final ttl =
        (dns[pos + 4] << 24) |
        (dns[pos + 5] << 16) |
        (dns[pos + 6] << 8) |
        dns[pos + 7];
    final rdLength = u16(pos + 8);
    pos += 10;
    if (pos + rdLength > dns.length) return null;
    if (type == 16) {
      // TXT: one or more length-prefixed character strings.
      final value = StringBuffer();
      var at = pos;
      final end = pos + rdLength;
      while (at < end) {
        final len = dns[at];
        if (at + 1 + len > end) return null;
        value.write(
          utf8.decode(dns.sublist(at + 1, at + 1 + len), allowMalformed: true),
        );
        at += 1 + len;
      }
      records.add(PakrrTxtRecord(name.$1, value.toString(), ttl));
    }
    pos += rdLength;
  }
  return records;
}

/// The `_write` relay URLs of a DNS packet, or null when
/// the packet is malformed, carries no `_write` TXT record,
/// or a `_write` value is not a ws(s) relay URL.
List<String>? pakrrWriteRelays(List<int> dns) {
  final records = parsePakrrTxtRecords(dns);
  if (records == null) return null;
  final relays = <String>[];
  for (final record in records) {
    // Names are relative to the npub TLD; accept the bare
    // `_write` and a full `_write.<npub>` alike.
    if (record.name != '_write' && !record.name.startsWith('_write.')) {
      continue;
    }
    final uri = Uri.tryParse(record.value);
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty) {
      return null;
    }
    if (!relays.contains(record.value)) relays.add(record.value);
  }
  return relays.isEmpty ? null : relays;
}

/// Builds an uncompressed DNS answer packet holding one
/// `_write` TXT record per relay URL, the shape a NIP-0A
/// client signs into its PAKRR packet.
Uint8List buildPakrrDnsPacket(List<String> writeRelays, {int ttl = 3600}) {
  final out = BytesBuilder();
  void u16(int v) => out.add([(v >> 8) & 0xFF, v & 0xFF]);
  u16(0); // id
  u16(0x8400); // authoritative answer
  u16(0); // questions
  u16(writeRelays.length); // answers
  u16(0); // authorities
  u16(0); // additionals
  for (final relay in writeRelays) {
    out.add([6, ...ascii.encode('_write'), 0]);
    u16(16); // TXT
    u16(1); // IN
    out.add([
      (ttl >> 24) & 0xFF,
      (ttl >> 16) & 0xFF,
      (ttl >> 8) & 0xFF,
      ttl & 0xFF,
    ]);
    final value = utf8.encode(relay);
    if (value.length > 255) {
      throw ArgumentError('relay URL too long for one TXT string: $relay');
    }
    u16(value.length + 1);
    out.add([value.length, ...value]);
  }
  return out.toBytes();
}

/// Why a candidate packet was refused, or null when it was
/// stored. [older] is the gateway's 409 case.
enum PakrrRejection { invalid, older }

/// Stores and serves PAKRR signed packets in the relay's
/// SQLite database, newest per pubkey, verifying the
/// kind 20007 envelope signature and the `_write` records
/// before anything is kept.
class PakrrStore {
  /// Creates the store over [db], creating its table;
  /// per-request statements go through [prepared] (the
  /// store's prepared-statement cache) instead of
  /// re-parsing their SQL on every gateway GET/PUT.
  PakrrStore(this._db, this._prepared) {
    _db.execute(
      'CREATE TABLE IF NOT EXISTS pakrr_packets ('
      'pubkey TEXT PRIMARY KEY, '
      'timestamp_us INTEGER NOT NULL, '
      'payload BLOB NOT NULL)',
    );
  }

  final Database _db;
  final PreparedStatements _prepared;

  /// The newest gateway payload stored for [pubkeyHex]
  /// (signature + timestamp + DNS packet), or null.
  Uint8List? payloadFor(String pubkeyHex) {
    final rows = _prepared.selectPrepared(
      'SELECT payload FROM pakrr_packets WHERE pubkey = ?',
      [pubkeyHex],
    );
    if (rows.isEmpty) return null;
    return rows.first['payload'] as Uint8List;
  }

  /// The write relays of the newest packet for [pubkeyHex].
  List<String>? writeRelaysFor(String pubkeyHex) {
    final payload = payloadFor(pubkeyHex);
    if (payload == null) return null;
    return pakrrWriteRelays(payload.sublist(72));
  }

  /// Verifies and stores a gateway payload for [pubkeyHex].
  /// Returns null when stored, or why it was refused: a bad
  /// signature, malformed DNS, no valid `_write` record, a
  /// timestamp too far in the future, or a packet older
  /// than the one already held.
  PakrrRejection? putPayload(String pubkeyHex, List<int> payload) {
    if (payload.length < 72 || payload.length > pakrrMaxPayloadBytes) {
      return PakrrRejection.invalid;
    }
    final sig = bytesToHex(payload.sublist(0, 64));
    var timestampUs = 0;
    for (var i = 0; i < 8; i++) {
      timestampUs = (timestampUs << 8) | payload[64 + i];
    }
    final dns = payload.sublist(72);
    return _put(pubkeyHex, sig, timestampUs, dns, payload);
  }

  /// Verifies and stores a kind 20007 envelope [event]
  /// received over WebSocket. The event signature was
  /// already checked by the normal EVENT path; here the
  /// shape (no tags, base64 DNS packet with valid `_write`
  /// records) and freshness are checked.
  PakrrRejection? putEvent(Event event) {
    if (event.kind != pakrrKind || event.tags.isNotEmpty) {
      return PakrrRejection.invalid;
    }
    final List<int> dns;
    try {
      dns = base64Decode(event.content);
    } on FormatException {
      return PakrrRejection.invalid;
    }
    final timestampUs = event.createdAt * 1000000;
    final payload = Uint8List(72 + dns.length)
      ..setRange(0, 64, hexToBytes(event.sig))
      ..setRange(72, 72 + dns.length, dns);
    for (var i = 0; i < 8; i++) {
      payload[64 + i] = (timestampUs >> (56 - 8 * i)) & 0xFF;
    }
    return _put(
      event.pubkey,
      event.sig,
      timestampUs,
      dns,
      payload,
      signatureAlreadyVerified: true,
    );
  }

  PakrrRejection? _put(
    String pubkeyHex,
    String sig,
    int timestampUs,
    List<int> dns,
    List<int> payload, {
    bool signatureAlreadyVerified = false,
  }) {
    if (dns.isEmpty || dns.length > pakrrMaxDnsBytes) {
      return PakrrRejection.invalid;
    }
    // Same future lead the relay allows created_at (900 s):
    // a packet from year 9999 would pin itself forever.
    final nowUs = DateTime.now().microsecondsSinceEpoch;
    if (timestampUs <= 0 || timestampUs > nowUs + 900 * 1000000) {
      return PakrrRejection.invalid;
    }
    if (pakrrWriteRelays(dns) == null) return PakrrRejection.invalid;
    if (!signatureAlreadyVerified &&
        !_signatureVerifies(pubkeyHex, sig, timestampUs, dns)) {
      return PakrrRejection.invalid;
    }
    final rows = _prepared.selectPrepared(
      'SELECT timestamp_us FROM pakrr_packets WHERE pubkey = ?',
      [pubkeyHex],
    );
    if (rows.isNotEmpty && (rows.first['timestamp_us'] as int) >= timestampUs) {
      return PakrrRejection.older;
    }
    _prepared.executePrepared(
      'INSERT OR REPLACE INTO pakrr_packets '
      '(pubkey, timestamp_us, payload) VALUES (?, ?, ?)',
      [pubkeyHex, timestampUs, Uint8List.fromList(payload)],
    );
    final count =
        _prepared
                .selectPrepared(
                  'SELECT COUNT(*) AS n FROM pakrr_packets',
                  const [],
                )
                .first['n']
            as int;
    if (count > pakrrMaxPackets) {
      _prepared.executePrepared(
        'DELETE FROM pakrr_packets WHERE pubkey IN '
        '(SELECT pubkey FROM pakrr_packets '
        'ORDER BY timestamp_us ASC LIMIT ?)',
        [count - pakrrMaxPackets],
      );
    }
    return null;
  }

  bool _signatureVerifies(
    String pubkeyHex,
    String sig,
    int timestampUs,
    List<int> dns,
  ) {
    final content = base64Encode(dns);
    // Signing section: created_at is the timestamp in
    // seconds. The verification section of the draft
    // reconstructs with the raw seq; accept either so
    // packets from both readings verify.
    for (final createdAt in {timestampUs ~/ 1000000, timestampUs}) {
      final id = Event.computeId(pubkeyHex, createdAt, pakrrKind, [], content);
      if (verifySignature(pubkeyHex, hexToBytes(id), sig)) return true;
    }
    return false;
  }
}
