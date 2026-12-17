/// First part of the event-shape validator chain: C7 chat,
/// classifieds, marketplace, web bookmarks, public messages,
/// payment targets, forum threads, OpenTimestamps seals,
/// nsites, wiki, highlights, zaps, zap goals, app handlers
/// and articles. It returns the first rejection reason, or
/// null when the event passes, in the same order the checks
/// used to run inside the EVENT handler.
library;

import '../article.dart';
import '../chat_c7.dart';
import '../classified.dart';
import '../highlight.dart';
import '../payment_target.dart';
import '../event.dart';
import '../forum.dart';
import '../app_handler.dart';
import '../web_bookmark.dart';
import '../public_message.dart';
import '../marketplace.dart';
import '../zap_target.dart';
import '../ots_stamp.dart';
import '../nsite_site.dart';
import '../wiki.dart';
import '../zap.dart';

/// First rejection reason from this part of the chain, or
/// null if [event] passes every validator here.
///
/// The checks run in a fixed order and each one only applies
/// to its own kinds (or to its tag wherever it appears), so
/// an unrelated event passes through untouched: NIP-C7 chat
/// (kind 9), NIP-99 classifieds (30402/30403), NIP-15
/// marketplace (30017-30020, 1021, 1022), NIP-B0 web
/// bookmarks (39701), NIP-A4 public messages (24), NIP-A3
/// payment targets (10133 and the `payto` tag), NIP-7D forum
/// threads (11), NIP-03 OpenTimestamps attestations (1040),
/// NIP-5A nsite manifests (15128/35128/5128), NIP-54 wiki
/// (30818/818/30819), NIP-84 highlights (9802), NIP-57 zaps
/// (the 9734 zap request is rejected outright because it
/// belongs to the recipient's LNURL callback, never to a
/// relay; the 9735 receipt and the `zap` split tag are
/// validated), NIP-75 zap goals (9041 and the `goal` tag),
/// NIP-89 app handlers (31989/31990 and the `client` tag)
/// and NIP-23 articles (30023/30024). The detailed shape
/// rules live in each NIP's own validator; this function
/// only chains them.
String? invalidContentReason(Event event) {
  // NIP-C7: kind 9 with content and a well-formed q tag when replying.
  final c7Reason = invalidChatC7Reason(event);
  if (c7Reason != null) return c7Reason;
  // NIP-99: classified 30402 / draft 30403 well formed
  // (d+title+description, price/status/published_at/image/g).
  final classifiedReason = invalidClassifiedReason(event);
  if (classifiedReason != null) return classifiedReason;
  // NIP-15: marketplace well formed (stall 30017, product 30018, booth
  // 30019, auction 30020, bid 1021, confirmation 1022; d = JSON id,
  // zones/prices).
  final marketplaceReason = invalidMarketplaceReason(event);
  if (marketplaceReason != null) return marketplaceReason;
  // NIP-B0: web bookmark 39701 well formed (d = canonical URI, https
  // without scheme; title/published_at/t).
  final bookmarkReason = invalidWebBookmarkReason(event);
  if (bookmarkReason != null) return bookmarkReason;
  // NIP-A4: public message kind 24 well formed (text, unique p
  // recipients with ws(s) hint, no e tag: no threads; inbox/outbox
  // routing is the client's).
  final messageReason = invalidPublicMessageReason(event);
  if (messageReason != null) return messageReason;
  // NIP-A3: payto payment target well formed wherever it appears
  // (lowercase type, address without blanks, unique pair; kind 10133
  // replaceable, without payto the list is empty; validating the
  // network is the client's).
  final paymentTargetReason = invalidPaymentTargetReason(event);
  if (paymentTargetReason != null) return paymentTargetReason;
  // NIP-7D: forum thread kind 11 well formed (text and a unique
  // one-line title if present; without title it enters, it is a SHOULD.
  // Replies are 1111 NIP-22 root K=11).
  final forumReason = invalidForumReason(event);
  if (forumReason != null) return forumReason;
  // NIP-03: OpenTimestamps attestation kind 1040 well formed (unique
  // e/k and .ots in base64 that parses whole, digest = sealed id and at
  // least one Bitcoin attestation; verifying it against the chain is
  // the client's).
  final stampReason = invalidOtsStampReason(event);
  if (stampReason != null) return stampReason;
  // NIP-5A: nsite root manifest 15128 (no d), named 35128 (d 1-13
  // [a-z0-9-]) and snapshot 5128 (a + x MUST) well formed: absolute
  // path->sha256 without repeated paths, recomputed x aggregate, copy
  // with a+A or none, server/title/description/source/app. The relay
  // does not host the site or download blobs: it stores and serves
  // manifests.
  final nsiteReason = invalidNsiteReason(event);
  if (nsiteReason != null) return nsiteReason;
  // NIP-54: wiki 30818 (normalized d, title/summary, fork/defer in
  // a+e), merge 818 (destination a+p, source e) and redirect 30819 (a
  // to another topic) well formed.
  final wikiReason = invalidWikiReason(event);
  if (wikiReason != null) return wikiReason;
  // NIP-84: highlight 9802 well formed (source e/a/i/r, p
  // author/editor/mention, context/comment; in quote highlights,
  // mentions and source marked).
  final highlightReason = invalidHighlightReason(event);
  if (highlightReason != null) return highlightReason;
  // NIP-57: the zap request 9734 goes straight to the recipient's LNURL
  // callback, never published on relays; the receipt 9735 is validated
  // whole (bolt11, description with the signed coherent request,
  // preimage) and the zap split tag wherever it appears.
  if (event.kind == kindZapRequest) {
    return 'invalid: zap request kind 9734 va al callback LNURL, '
        'no se publica en relays (NIP-57)';
  }
  final zapReason = invalidZapReason(event);
  if (zapReason != null) return zapReason;
  // NIP-75: zap goal 9041 well formed (amount/relays required,
  // closed_at/image/summary/r/a) and goal tag wherever it appears;
  // beneficiaries go in zap tags (57).
  final zapTargetReason = invalidZapTargetReason(event);
  if (zapTargetReason != null) return zapTargetReason;
  // NIP-89: recommendation 31989 (d = recommended kind, a tags to 31990
  // cards with optional hint/platform), card 31990 (d, k tags,
  // web/ios/android templates with <bech32>, latest/next to 35128
  // manifests, metadata or empty content) and client tag wherever it
  // appears.
  final appHandlerReason = invalidAppHandlerReason(event);
  if (appHandlerReason != null) return appHandlerReason;
  // NIP-23: article 30023 / draft 30024 well formed.
  final articleReason = invalidArticleReason(event);
  if (articleReason != null) return articleReason;
  return null;
}
