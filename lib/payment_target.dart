/// NIP-A3, relay side: `payto` payment destinations. A
/// kind 10133 event (replaceable per author, generic
/// NIP-01 replacement) declares where to get paid on any
/// network or platform with `payto` tags of three
/// elements: the tag name, a type and an address. The
/// type is always lowercase (`bitcoin`, `lightning`,
/// `bip352`, `cashme`, or an unknown one, which the
/// client renders as an RFC 8905 `payto://` URI built
/// from the type and the address) and the address is
/// exactly as that network uses it (an on-chain address,
/// a lightning address, a username, a `$cashtag`, or one
/// carrying its own scheme, e.g. `bitcoincash:` followed
/// by the address).
///
/// Validating each type against its network (the
/// checksum of a bitcoin address, the shape of a PayPal
/// username) is the client's job, as the spec says: the
/// relay only requires the tag shape, stores and relays
/// the event, and serves the kind 10133 by author and
/// kind. The tag is validated wherever it appears,
/// because its format is the same in any event. A kind
/// 10133 without `payto` tags is the emptied list: it
/// replaces the previous one and withdraws the
/// destinations, with no need for a kind 5 deletion. The
/// same type with different addresses coexists (two
/// bitcoin wallets); an exactly repeated pair adds
/// nothing and is rejected. Unknown tags pass through.
library;

import 'event.dart';

String _invalid(String detail) => 'invalid: $detail (NIP-A3)';

/// Lowercase type: an initial letter, then letters,
/// digits or single separators (`bip352`, `bitcoincash`).
final _typePattern = RegExp(r'^[a-z][a-z0-9]*([._-][a-z0-9]+)*$');
final _whitespaceOrControl = RegExp(r'[\s\x00-\x1f\x7f]');

/// Returns null when there is no `payto` tag or when
/// every `payto` tag is well formed; otherwise returns
/// the rejection reason. A kind 10133 without `payto`
/// tags is valid (the emptied list); the tag shape is
/// required wherever the tag appears.
String? invalidPaymentTargetReason(Event event) {
  // With no payto tag there is nothing to validate (a
  // kind 10133 without payto is the emptied list), so the
  // tags of every EVENT are not scanned.
  if (!event.hasTag('payto')) return null;
  final seen = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty || tag[0] != 'payto') continue;
    if (tag.length != 3) {
      return _invalid(
        'tag payto debe ser '
        '["payto", <tipo>, <dirección>]',
      );
    }
    if (!_typePattern.hasMatch(tag[1])) {
      return _invalid(
        'tipo payto debe ir en minúscula, '
        'sin espacios: ${tag[1]}',
      );
    }
    final address = tag[2];
    if (address.isEmpty || address.contains(_whitespaceOrControl)) {
      return _invalid(
        'dirección payto vacía o con '
        'espacios/control: una dirección, usuario o '
        'handle va sin blancos',
      );
    }
    if (!seen.add('${tag[1]}\x00$address')) {
      return _invalid(
        'destino payto repetido: '
        '${tag[1]} $address',
      );
    }
  }
  return null;
}
