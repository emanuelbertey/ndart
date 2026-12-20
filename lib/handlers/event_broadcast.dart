/// Live broadcast of an accepted event to the candidate
/// subscriptions by kind, with the per-connection gates
/// (authenticated recipient for DM/gift wrap/wallet/remote
/// signing, owner for app data/drafts, and private NIP-29
/// group).
library;

import '../ws_connection.dart';

import '../wallet.dart';
import '../draft.dart';
import '../app_data.dart';
import '../broadcast.dart';
import '../event.dart';
import '../remote_signing.dart';
import '../gift_wrap.dart';
import '../group_gate.dart';
import '../direct_message.dart';
import '../session.dart';

/// Broadcasts [event], already accepted, to the candidate
/// subscriptions by kind/author in [session] whose filters match,
/// applying the privacy gates once per connection: NIP-17/59
/// gift wrap, NIP-46 remote signing and NIP-47 wallet traffic
/// only to the authenticated recipient, NIP-04 DMs only to the
/// authenticated author or recipient, NIP-78 app data and NIP-37
/// drafts only to their authenticated owner, and private/hidden
/// NIP-29 groups only to authenticated members. The event is
/// encoded only once and per subId only the prefix is prepended.
void broadcastEvent(Session session, Event event) {
  // NIP-17/59: gift wrap recipients (stored 1059 and ephemeral
  // 21059), computed once per event (the list used to be rebuilt
  // for every connected client).
  final recipients =
      isGiftWrap(event.kind) ? giftWrapRecipients(event) : const <String>[];
  // NIP-46: recipient of the 24133, once per event.
  final recipient46 =
      isRemoteSigning(event.kind) ? remoteSigningRecipient(event) : null;
  // NIP-47: recipient of the wallet request/reply/notification,
  // once per event.
  final recipient47 =
      isPrivateWallet(event.kind) ? walletRecipient(event) : null;
  // NIP-04: recipient of the kind 4, once per event.
  final recipient04 =
      isDirectMessage(event.kind) ? directMessageRecipient(event) : null;
  // The event is encoded once and per distinct subId only the
  // prefix is concatenated (broadcast.dart): before, every distinct
  // subId paid the full jsonEncode, and with 1,000 connections each
  // with its own subId a 2 KB event cost 31.4 ms of main thread per
  // broadcast (0.8 ms with the prefix,
  // an external bench).
  final texts = EventTexts(event);
  // NIP-29: the group gate is resolved once per event (tags plus
  // state), not per client (see groupGate in group_gate.dart).
  final gate = groupGate(session, event);
  // Only the candidate subscriptions by kind/author (indexes in
  // session.dart): before, every live subscription was tested
  // against every event, even when it asked for unrelated kinds or
  // authors. The per-connection gates are resolved once per
  // candidate connection and cached for its other subscriptions.
  final gateByConnection = <WsConnection, bool>{};
  bool passes(WsConnection ws) => gateByConnection.putIfAbsent(ws, () {
        final authenticated = session.authenticated[ws] ?? const <String>{};
        // [server] private = false (--dev): live private
        // events go to every matching subscription, no
        // AUTH gate (the NIP-29 group gate still applies).
        if (!session.config.privateEvents) return gate(authenticated);
        // NIP-17/59: live gift wrap (1059 and the ephemeral 21059)
        // only goes to its recipient authenticated on that
        // connection.
        if (isGiftWrap(event.kind) && !recipients.any(authenticated.contains)) {
          return false;
        }
        // NIP-46: live remote-signing requests/replies only go to
        // their recipient authenticated on that connection.
        if (recipient46 != null && !authenticated.contains(recipient46)) {
          return false;
        }
        // NIP-47: live wallet traffic only goes to its recipient
        // authenticated on that connection.
        if (recipient47 != null && !authenticated.contains(recipient47)) {
          return false;
        }
        // NIP-04: the live legacy DM only goes to its author or its
        // recipient authenticated on that connection.
        if (recipient04 != null &&
            !authenticated.contains(recipient04) &&
            !authenticated.contains(event.pubkey)) {
          return false;
        }
        // NIP-78/37: live app data and drafts only go to their owner
        // authenticated on that connection.
        if ((isDataApp(event.kind) || isDraft(event.kind)) &&
            !authenticated.contains(event.pubkey)) {
          return false;
        }
        // NIP-29: a live private/hidden group only goes to members
        // authenticated on that connection.
        return gate(authenticated);
      });
  for (final sub in session.candidates(event)) {
    if (!passes(sub.ws)) continue;
    if (sub.filters.any((f) => f.matches(event))) {
      // Already in this subscription's history reply (or
      // delivered live once): the announcement can lag
      // the REQ that included it, see Session.markDelivered.
      if (session.markDelivered(sub, event.id)) continue;
      session.sendBytes(sub.ws, texts.bytesFor(sub.subId));
    }
  }
  session.onBroadcast?.call(event);
}
