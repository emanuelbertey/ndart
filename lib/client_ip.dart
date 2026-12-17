/// The client's real IP for the per-IP limits.
///
/// Behind a local proxy (Caddy on the same machine, xlbit's
/// home deployment) the TCP connection always arrives from
/// 127.0.0.1: without this, the per-IP connection cap and
/// the per-IP rates are shared by ALL visitors and visitor
/// 101 is rejected 429 on their first connection (measured
/// on Emanuel's public relay, 2026-12-17: 429 with a single
/// own connection).
///
/// The X-Forwarded-For header is only trusted when the
/// connecting peer is loopback, i.e. a proxy on the same
/// machine: a direct internet client cannot spoof its IP
/// with the header. The LAST chain entry is taken, the one
/// the local proxy appended with the IP it saw; earlier
/// entries may have been invented by the client.
library;

import 'dart:io';

/// True when [ip] is a loopback address (127.0.0.0/8 or ::1).
bool isLoopback(String? ip) {
  if (ip == null) return false;
  final address = InternetAddress.tryParse(ip);
  return address != null && address.isLoopback;
}

/// The IP the per-IP limits should key on: [connectionIp] (the
/// TCP peer) unless that peer is loopback and [xForwardedFor]
/// carries a valid last entry, which is then the real client
/// behind the local proxy. A missing or malformed header
/// falls back to [connectionIp].
String clientIp(String? connectionIp, String? xForwardedFor) {
  if (!isLoopback(connectionIp) || xForwardedFor == null) {
    return connectionIp ?? '';
  }
  final last = xForwardedFor.split(',').last.trim();
  final address = InternetAddress.tryParse(last);
  if (address == null) return connectionIp ?? '';
  return address.address;
}
