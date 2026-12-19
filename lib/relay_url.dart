/// Whether a string is a ws/wss relay URL with a host,
/// shared by the validators that check relay hints
/// (contacts kind 3, gift wrap 1059/21059, direct message
/// kind 4, channel kinds 41-44, poll kinds 1068/1018, badge
/// kinds 8/10008/30008, draft checkpoint kind 1234,
/// calendar kinds 31922-31925, wallet kinds 23194-23197,
/// remote signing kind 24133).
library;

/// Whether [text] is a ws/wss URL with a host. The common
/// shape (lowercase scheme, plain host, optional digit
/// port, printable ASCII path) is accepted by scanning:
/// `Uri.tryParse` per hint cost ~0.35 us, so a gift wrap
/// with one `p` hint paid ~2.16 us of validation against
/// ~0.55 us scanned, and a 100-follow contact list ~180 us
/// against ~28 us, AOT, alternating rounds
/// (.tmp/bench_giftwrap1713.dart and
/// .tmp/bench_contacts1628.dart, which also sweep old
/// against new over tens of thousands of hint shapes).
/// Anything outside the common shape falls back to
/// `Uri.tryParse`, so acceptance is unchanged.
bool isValidRelayUrl(String text) {
  var i = 0;
  if (text.startsWith('wss://')) {
    i = 6;
  } else if (text.startsWith('ws://')) {
    i = 5;
  } else {
    return _isValidRelayUrlSlow(text);
  }
  final start = i;
  var colonPos = -1;
  var portDigits = 0;
  for (; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x2f || c == 0x3f || c == 0x23) break; // / ? #
    if (c == 0x3a) {
      // :
      if (colonPos != -1) return _isValidRelayUrlSlow(text);
      colonPos = i;
      continue;
    }
    if (colonPos != -1) {
      if (c < 0x30 || c > 0x39) return _isValidRelayUrlSlow(text);
      if (++portDigits > 5) return _isValidRelayUrlSlow(text);
      continue;
    }
    final hostChar = (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x2d || // -
        c == 0x2e || // .
        c == 0x5f; // _
    if (!hostChar) return _isValidRelayUrlSlow(text);
  }
  final hostEnd = colonPos != -1 ? colonPos : i;
  if (hostEnd == start) return _isValidRelayUrlSlow(text);
  if (colonPos != -1) {
    if (portDigits == 0) return _isValidRelayUrlSlow(text);
    var port = 0;
    for (var j = colonPos + 1; j < i; j++) {
      port = port * 10 + (text.codeUnitAt(j) - 0x30);
    }
    if (port > 65535) return _isValidRelayUrlSlow(text);
  }
  for (var j = i; j < text.length; j++) {
    final c = text.codeUnitAt(j);
    if (c < 0x21 || c > 0x7e) return _isValidRelayUrlSlow(text);
    if (c == 0x25 || // %
        c == 0x5c || // backslash
        c == 0x5e || // ^
        c == 0x60 || // `
        c == 0x7b || // {
        c == 0x7d || // }
        c == 0x7c || // |
        c == 0x3c || // <
        c == 0x3e || // >
        c == 0x22 || // "
        c == 0x5b || // [
        c == 0x5d) {
      // ]
      return _isValidRelayUrlSlow(text);
    }
  }
  return true;
}

bool _isValidRelayUrlSlow(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}
