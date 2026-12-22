/// NIP-60 Cashu wallet, relay side: the wallet state lives
/// on relays NIP-44-encrypted to the owner's own key, so it
/// follows them between apps. The relay decrypts nothing
/// and does not validate proofs against the mint (that is
/// the client's job, per the spec appendix): it validates
/// the shape so plaintext state — the wallet private key or
/// the unspent proofs, which are money — never gets in or
/// is broadcast.
///
/// Kind 17375 (replaceable, generic NIP-01 replacement):
/// the wallet. Inside the encryption go the `privkey` tag
/// (a wallet-only key for P2PK/nutzaps, distinct from the
/// Nostr identity) and one or more `mint` tags. Those tags
/// are private: a public `privkey` or `mint` would leak
/// exactly what the encryption protects, so apart from
/// routing tags (`-`/`nonce`/`expiration`) no public tags
/// are allowed.
///
/// Kind 7375: unspent proofs from one mint (inside: `mint`,
/// `unit`, `proofs` and `del` with the token events
/// destroyed when creating this one). Same rule: no public
/// tags beyond routing. When spending, the client deletes
/// the 7375 with kind 5 (with a `k` `7375` tag, a MUST in
/// the spec so the transition can be filtered; a deletion
/// without that tag is not blocked: preventing spent
/// proofs from being deleted would be worse than losing
/// the filter) and creates another one with the change.
///
/// Kind 7376: optional spending history. Inside the
/// encryption go `direction` in/out, `amount`, `unit` and
/// the created/destroyed `e` tags; the only public tags
/// the spec allows are `e` marked `redeemed` (a redeemed
/// nutzap, so the sender knows it was claimed), with an
/// optional ws(s) hint, and the `p` of that nutzap's sender
/// (NIP-61; without a matching redeemed `e` it is not
/// allowed, it would leak the link without marking a
/// redemption). A public created/destroyed `e` would leak
/// the history and is rejected.
///
/// Kind 7374: a mint quote pending redemption, NIP-44
/// content holding the quote id. Public tags from the
/// spec: one http(s) `mint` and an `expiration` (NIP-40,
/// SHOULD be 2 weeks: without expiration the quote stays
/// forever; the timestamp shape and expiry are enforced by
/// expiration.dart).
///
/// Serving: as the spec says, it is requested by
/// `authors`+`kinds` without AUTH — the content is already
/// encrypted to oneself and any relay stores it — so there
/// is no owner gate as in NIP-37/78; whoever wants more
/// privacy publishes with a `-` tag (NIP-70) and only gets
/// in authenticated.
library;

import 'event.dart';
import 'nip44.dart';

/// Kind 7374: mint quote pending redemption.
const kindQuoteCashu = 7374;

/// Kind 7375: unspent Cashu proofs from one mint.
const kindTokenCashu = 7375;

/// Kind 7376: optional Cashu spending history.
const kindCashuHistory = 7376;

/// Kind 17375: the Cashu wallet (replaceable).
const kindCashuWallet = 17375;

/// All the NIP-60 kinds this file validates.
const kindsCashu = {
  kindQuoteCashu,
  kindTokenCashu,
  kindCashuHistory,
  kindCashuWallet,
};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _noSpaces = RegExp(r'^\S+$');

/// Public routing tags that leak no wallet state.
const _routing = {'-', 'nonce', 'expiration'};

String _invalid(String detail) => 'invalid: $detail (NIP-60)';

bool _url(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      schemes.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      _noSpaces.hasMatch(value);
}

/// Null when it is not a NIP-60 kind or it is well formed;
/// the rejection reason otherwise.
String? invalidCashuReason(Event event) {
  if (!kindsCashu.contains(event.kind)) return null;

  // The content is money or the key that unlocks it: it only
  // gets in as a NIP-44 v2 payload, never in plaintext.
  if (!isValidNip44Payload(event.content)) {
    return _invalid(
      'kind ${event.kind} sin payload NIP-44 v2 '
      'válido en content: el estado de la billetera va '
      'cifrado a la propia clave',
    );
  }

  switch (event.kind) {
    case kindCashuWallet:
    case kindTokenCashu:
      for (final t in event.tags) {
        if (t.isEmpty || _routing.contains(t[0])) continue;
        return _invalid(
          'kind ${event.kind} sin tags públicos: '
          'privkey/mint/proofs van cifrados en content, un tag '
          '"${t[0]}" los filtraría',
        );
      }
      return null;
    case kindCashuHistory:
      final seen = <String>{};
      final senders = <String>{};
      var redeemed = 0;
      for (final t in event.tags) {
        if (t.isEmpty || _routing.contains(t[0])) continue;
        if (t[0] == 'p') {
          // NIP-61: p of the redeemed nutzap's sender.
          if (t.length < 2 ||
              t.length > 3 ||
              !_hex64.hasMatch(t[1]) ||
              (t.length == 3 &&
                  t[2].isNotEmpty &&
                  !_url(t[2], {'ws', 'wss'}))) {
            return _invalid(
              'tag p público de historial 7376 debe '
              'ser ["p", <emisor hex64>, <hint ws(s)>?] del '
              'nutzap redeemed (NIP-61)',
            );
          }
          if (!senders.add(t[1])) {
            return _invalid('tag p repetido en historial 7376: ${t[1]}');
          }
          continue;
        }
        if (t[0] != 'e') {
          return _invalid(
            'historial kind 7376 sin tags públicos '
            'salvo e redeemed y p del emisor: direction/amount/'
            'unit y los e created/destroyed van cifrados, un tag '
            '"${t[0]}" filtraría el historial',
          );
        }
        if (t.length != 4 ||
            !_hex64.hasMatch(t[1]) ||
            (t[2].isNotEmpty && !_url(t[2], {'ws', 'wss'})) ||
            t[3] != 'redeemed') {
          return _invalid(
            'tag e público de historial 7376 debe '
            'ser ["e", <id hex64>, <hint ws(s) o "">, "redeemed"]; '
            'created/destroyed van cifrados en content',
          );
        }
        if (!seen.add(t[1])) {
          return _invalid(
            'tag e redeemed repetido en historial '
            '7376: ${t[1]}',
          );
        }
        redeemed++;
      }
      if (senders.isNotEmpty && redeemed == 0) {
        return _invalid(
          'tag p en historial 7376 sin e redeemed: '
          'el p es el emisor del nutzap cobrado (NIP-61), sin '
          'cobro señalado filtra el vínculo',
        );
      }
      return null;
    case kindQuoteCashu:
      final mints = [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == 'mint') t,
      ];
      if (mints.length != 1 ||
          mints.single.length != 2 ||
          !_url(mints.single[1], {'http', 'https'})) {
        return _invalid(
          'quote kind 7374 exige exactamente un '
          'tag mint con la URL http(s) del mint',
        );
      }
      final expirations = [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == 'expiration') t,
      ];
      if (expirations.length != 1) {
        return _invalid(
          'quote kind 7374 exige un tag '
          'expiration (NIP-40, 2 semanas en la spec) para que '
          'el quote vencido se purgue solo',
        );
      }
      for (final t in event.tags) {
        if (t.isEmpty || _routing.contains(t[0]) || t[0] == 'mint') {
          continue;
        }
        return _invalid(
          'quote kind 7374 solo lleva tags mint y '
          'expiration públicos: el quote-id va cifrado, un tag '
          '"${t[0]}" lo filtraría',
        );
      }
      return null;
    default:
      return null;
  }
}
