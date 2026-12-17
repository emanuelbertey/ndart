/// Fourth part of the event-shape validator chain: lists,
/// external identities, ecash, P2P orders, drafts, app
/// data, torrents, communities, software, slash commands,
/// profile metadata and generic tags (emoji, content
/// warning, alt, delegation, proxy, voice). It returns
/// the first rejection reason, or null when the event
/// passes every check in this part.
library;

import '../archivos_http.dart';
import '../content_warning.dart';
import '../blossom.dart';
import '../draft.dart';
import '../cashu.dart';
import '../slash_command.dart';
import '../community.dart';
import '../external_content.dart';
import '../app_data.dart';
import '../delegation.dart';
import '../emoji.dart';
import '../event.dart';
import '../geocaching.dart';
import '../external_identities.dart';
import '../dns_identifier.dart';
import '../relay_list.dart';
import '../lists.dart';
import '../relay_monitoring.dart';
import '../mint_ecash.dart';
import '../nutzap.dart';
import '../p2p_order.dart';
import '../profile.dart';
import '../bridged.dart';
import '../alt_summary.dart';
import '../software.dart';
import '../torrent.dart';
import '../voice.dart';

/// First rejection reason from this part of the chain, or
/// null if [event] passes every validator here.
///
/// The checks run in a fixed order and each one only
/// applies to its own kinds (or to its tag wherever it
/// appears), so an unrelated event passes through
/// untouched. Order matters where kinds or tags overlap,
/// so that each event is rejected naming its own NIP:
/// NIP-B7 Blossom server list (10063) and NIP-96 HTTP
/// file-server list (10096) run before the generic
/// NIP-51 lists/sets, NIP-65 relay list (10002) and
/// NIP-66 relay discovery/monitor announcements
/// (30166/10166) come next, then NIP-CD slash commands
/// (31992/10992), NIP-CC geocaching, NIP-39 external
/// identities (10011), NIP-87 ecash mint announcements,
/// NIP-60 Cashu wallet, NIP-61 nutzaps, NIP-69 P2P
/// orders (38383, before NIP-73 because its `k` tag is
/// sell/buy, not a kind), NIP-37 drafts, NIP-78 app data
/// (30078), NIP-35 torrents, NIP-72 communities and
/// NIP-82 software, all before the generic checks:
/// NIP-73 external identifiers, NIP-05 DNS identifier,
/// NIP-24 profile metadata and generic `t`/`r` tags,
/// NIP-30 emoji tag, NIP-36 content-warning tag, NIP-31
/// alt tag, NIP-26 delegation tag, NIP-48 proxy tag and
/// NIP-A0 voice messages (1222/1244). The detailed shape
/// rules live in each NIP's own validator; this function
/// only chains them.
String? invalidListsReason(Event event) {
  // NIP-B7: Blossom list 10063 (at least one base http(s) server, no
  // repeats or disguises). Runs before NIP-51, which also knows 10063,
  // to reject naming its NIP.
  final blossomReason = invalidBlossomReason(event);
  if (blossomReason != null) return blossomReason;
  // NIP-96: HTTP file-server list 10096 (at least one base http(s)
  // server, no repeats or disguises). Deprecated in favor of B7; the
  // relay stores the list, it is not a file server.
  final filesReason = motivoArchivosHttpInvalido(event);
  if (filesReason != null) return filesReason;
  // NIP-65: relay list 10002 (unique r ws(s), optional read/write
  // marker). Always serve/validate; publish its own only with auto_push
  // (relay_publication).
  final relaysReason = invalidRelayListReason(event);
  if (relaysReason != null) return relaysReason;
  // NIP-66: discovery 30166 (d URL/pubkey, rtt/n/T/N/R/t/k/g) and
  // monitor announcement 10166 (frequency/timeout/c/g).
  final monitoringReason = invalidRelayMonitoringReason(event);
  if (monitoringReason != null) return monitoringReason;
  // NIP-51: list/set well formed (items per kind, d on sets, encrypted
  // privates; kind 10002 is NIP-65, validated above).
  final listReason = invalidListReason(event);
  if (listReason != null) return listReason;
  // NIP-CD: slash definition 31992 (command/title/description, ordered
  // arg, s scopes) and installed 10992 (a only to 31992 definitions).
  // Runs after NIP-51, which already validated the list item shape.
  // Invocation is plain text in any event: not validated or executed.
  final slashReason = invalidSlashCommandReason(event);
  if (slashReason != null) return slashReason;
  // NIP-CC: geocaching 37516/7516/7517/37517 and log 1111 on a treasure
  // (d/name/g prefixes/D/T/S, verified with embedded signed coherent
  // 7517, collection with a to treasures). Runs before NIP-24: the
  // treasure r is a ws(s) relay, not a web URL.
  final geocachingReason = invalidGeocachingReason(event);
  if (geocachingReason != null) return geocachingReason;
  // NIP-39: external identities kind 10011 well formed (i tag
  // platform:identity + proof, shape per platform).
  final identitiesReason = invalidExternalIdentitiesReason(event);
  if (identitiesReason != null) return identitiesReason;
  // NIP-87: ecash mint announcement 38172 Cashu / 38173 Fedimint and
  // recommendation 38000 well formed (unique d, connection u per type,
  // nuts/modules, network n; on the recommendation k 38172/38173 and a
  // to that coordinate).
  final mintReason = invalidMintEcashReason(event);
  if (mintReason != null) return mintReason;
  // NIP-60: Cashu wallet well formed (17375/7375/7376/7374 with NIP-44
  // content to oneself; no public tags leaking
  // privkey/mint/proofs/history, except redeemed e on 7376 and
  // mint+expiration on quote 7374).
  final cashuReason = invalidCashuReason(event);
  if (cashuReason != null) return cashuReason;
  // NIP-61: nutzaps (info 10019 with relay/mint/P2PK pubkey different
  // from the identity; nutzap 9321 with P2PK proofs all locked to the
  // same key, mint u, unique p).
  final nutzapReason = invalidNutzapReason(event);
  if (nutzapReason != null) return nutzapReason;
  // NIP-69: P2P order 38383 well formed (spec required fields, k
  // sell/buy, f ISO 4217, s state, amt/fa/pm/premium, expires_at <=
  // expiration, z order). Runs before NIP-73: the order k is sell/buy,
  // not a kind.
  final orderReason = invalidP2pOrderReason(event);
  if (orderReason != null) return orderReason;
  // NIP-37: draft 31234 (unique d, required k, NIP-44 content or
  // empty=deleted), checkpoint 1234 (a to own 31234, NIP-44 content)
  // and private relays 10013 (no public tags, NIP-44 content). Before
  // NIP-51: 10013 is not a public list.
  final draftReason = invalidDraftReason(event);
  if (draftReason != null) return draftReason;
  // NIP-78: 30078 with a non-empty d tag (app/context).
  final appDataReason = invalidAppDataReason(event);
  if (appDataReason != null) return appDataReason;
  // NIP-35: torrent 2003 (title + x info hash v1 + file with size,
  // tracker/category t/catalog reference i) and comment 2004 (e
  // root/reply NIP-10) well formed. Runs before NIP-73/24: a torrent's
  // catalog i and uppercase category t (HD) are not those NIPs'.
  final torrentReason = invalidTorrentReason(event);
  if (torrentReason != null) return torrentReason;
  // NIP-72: community 34550 (d/name/description/image/rules, p
  // moderators, relays) and approval 4550 (community a, post e/a,
  // author p, k, embedded that verifies and matches; anyone approves,
  // the client decides).
  final communityReason = invalidCommunityReason(event);
  if (communityReason != null) return communityReason;
  // NIP-82: software well formed (card 32267, release 30063 with
  // d=i@version, asset 3063 with Appendix C MIME and Android/APK
  // requirements, set 30267 only with a to cards, certificate proof
  // 30509 and relay catalog 10067). Runs before NIP-73/24: the
  // release/asset i is the app id and the catalog r is ws(s), not those
  // NIPs'.
  final softwareReason = invalidSoftwareReason(event);
  if (softwareReason != null) return softwareReason;
  // NIP-73: external identifier i/I well formed with its type k/K
  // (except highlight 9802 source i, NIP-84; i on 10011/1063 belongs to
  // NIP-39/94 and is untouched). Runs after the specific ones so
  // 22/25/84 reject naming their NIP.
  final externalReason = invalidExternalContentReason(event);
  if (externalReason != null) return externalReason;
  // NIP-05: DNS identifier nip05 on kind 0 well formed
  // (<local-part>@<domain>, local-part only a-z0-9-_.); whether the
  // domain backs it is checked by the client, the relay does not
  // download the .well-known. Runs before NIP-24 so the rejection names
  // its NIP.
  final nip05Reason = invalidDnsIdentifierReason(event);
  if (nip05Reason != null) return nip05Reason;
  // NIP-24: kind 0 metadata well formed and generic t (lowercase
  // hashtag) / r (web URL) tags on any kind. Runs after the specific
  // validators so each NIP keeps rejecting with its own message.
  final profileReason = invalidProfileReason(event);
  if (profileReason != null) return profileReason;
  // NIP-30: emoji tag well formed wherever it appears (spec kinds
  // 0/1/1111/7/30315, items 10030/30030 and other kinds using it); runs
  // after the specific ones so 25/38/51 keep rejecting with their own
  // message.
  final emojiReason = invalidEmojiReason(event);
  if (emojiReason != null) return emojiReason;
  // NIP-36: content-warning tag well formed wherever it appears (at
  // most one, optional non-empty reason). Runs after picture/video so
  // 68/71 keep rejecting with their message.
  final warningReason = invalidContentWarningReason(event);
  if (warningReason != null) return warningReason;
  // NIP-31: alt tag well formed wherever it appears (at most one,
  // non-empty summary; without alt it still enters, it is a client
  // SHOULD and the spec is unrecommended). Runs after file/video/wallet
  // so 94/71/47 keep rejecting their alt with their own message.
  final altReason = invalidAltSummaryReason(event);
  if (altReason != null) return altReason;
  // NIP-26: delegation tag wherever it appears (delegator token over
  // delegate+conditions, kind/created_at within the delegation; without
  // the tag it enters as always, the spec is unrecommended but a false
  // attribution is not stored). The expensive part (Schnorr) only if
  // the tag is present.
  final delegationReason = invalidDelegationReason(event);
  if (delegationReason != null) return delegationReason;
  // NIP-48: bridged-event proxy tag well formed wherever it appears (a
  // single origin, id per protocol).
  final bridgedReason = invalidBridgedReason(event);
  if (bridgedReason != null) return bridgedReason;
  // NIP-A0: voice message 1222 / reply 1244 well formed (content direct
  // URL to the audio, imeta of that audio and, on 1244, NIP-22
  // root/parent structure). Runs after NIP-92, which already validated
  // each imeta's shape.
  final voiceReason = invalidVoiceReason(event);
  if (voiceReason != null) return voiceReason;
  return null;
}
