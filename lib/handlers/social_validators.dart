/// Second part of the event-shape validator chain: git,
/// contacts, reactions, reposts, comments, reports, code
/// snippets, subject tags, labels, badges, statuses,
/// polls, chess games and data vending machines. It
/// returns the first rejection reason, or null when the
/// event passes every check in this part.
library;

import '../chess.dart';
import '../subject.dart';
import '../code.dart';
import '../comment.dart';
import '../contacts.dart';
import '../dvm.dart';
import '../poll.dart';
import '../status.dart';
import '../label.dart';
import '../event.dart';
import '../git.dart';
import '../badge.dart';
import '../reaction.dart';
import '../report.dart';
import '../repost.dart';

/// First rejection reason from this part of the chain, or
/// null if [event] passes every validator here.
///
/// The checks run in a fixed order and each one only
/// applies to its own kinds (or to its tag wherever it
/// appears), so an unrelated event passes through
/// untouched. Order matters where kinds or tags overlap:
/// NIP-34 git events (30617/30618, 1617-1619, 1621,
/// 1630-1633, 10317) run first, because their `r` tag is
/// a commit and their `t` tag is a free label, not a
/// NIP-24 hashtag. Then come NIP-02 follow lists (3),
/// NIP-25 reactions (7/17), NIP-18 reposts (6/16) and
/// quote tags, NIP-22 comments (1111), and NIP-56
/// reports (1984). NIP-C0 code snippets (1337) run
/// before NIP-32, because the snippet `l` tag names the
/// programming language, not a label; NIP-14 note
/// subjects and NIP-32 labels (1985) follow. Next are
/// NIP-58 badges (30009/8/10008/30008), NIP-38 statuses
/// (30315), NIP-88 polls (1068/1018) and NIP-64 chess
/// games (64). NIP-90 data vending machines (5000-5999,
/// 6000-6999, 7000) run last in this part, before the
/// NIP-73 check elsewhere in the chain, because the
/// DVM `i` tag is the job input, not an external
/// content identifier. The detailed shape rules live in
/// each NIP's own validator; this function only chains
/// them.
String? invalidSocialReason(Event event) {
  // NIP-34: git well formed (repo 30617/state 30618, patch 1617, PR
  // 1618/update 1619, issue 1621, states 1630-1633, grasp 10317; r is a
  // commit and t a free label, not NIP-24).
  final gitReason = invalidGitReason(event);
  if (gitReason != null) return gitReason;
  // NIP-02: follow list kind 3 well formed (unique p hex64, ws/wss
  // relay hint, empty content or relay JSON).
  final contactsReason = invalidContactsReason(event);
  if (contactsReason != null) return contactsReason;
  // NIP-25: reaction kind 7/17 well formed (e/k+i, emoji).
  final reactionReason = invalidReactionReason(event);
  if (reactionReason != null) return reactionReason;
  // NIP-18: repost kind 6/16 well formed and valid quote q; the
  // embedded JSON must be the e-tag event, signed.
  final repostReason = invalidRepostReason(event);
  if (repostReason != null) return repostReason;
  // NIP-22: comment kind 1111 well formed (uppercase root, lowercase
  // parent, coherent K/k, never on kind 1).
  final commentReason = invalidCommentReason(event);
  if (commentReason != null) return commentReason;
  // NIP-56: report kind 1984 well formed (p + type in e/p/x).
  final reportReason = invalidReportReason(event);
  if (reportReason != null) return reportReason;
  // NIP-C0: code snippet 1337 well formed (content with code, lowercase
  // l language, unique name/extension/description/runtime, repeatable
  // SPDX license and dep without repeats, repo URL or 30617
  // coordinate). Runs before NIP-32: the snippet l is the language, not
  // a label.
  final codeReason = invalidCodeReason(event);
  if (codeReason != null) return codeReason;
  // NIP-14: note subject kind 1 well formed (a single subject tag, with
  // a one-line value).
  final subjectReason = invalidSubjectReason(event);
  if (subjectReason != null) return subjectReason;
  // NIP-32: label kind 1985 (l + target e/p/a/r/t, namespace mark L)
  // and L/l self-report on other kinds.
  final labelReason = invalidLabelReason(event);
  if (labelReason != null) return labelReason;
  // NIP-58: badges (definition 30009, award 8 only from the issuer, a/e
  // pairs in profile 10008 and set 30008).
  final badgeReason = invalidBadgeReason(event);
  if (badgeReason != null) return badgeReason;
  // NIP-38: status kind 30315 well formed (type d, at most one r/p/e/a
  // link, custom emoji in NIP-30 shape).
  final statusReason = invalidStateReason(event);
  if (statusReason != null) return statusReason;
  // NIP-88: poll kind 1068 / response kind 1018 well formed
  // (option/polltype/endsAt; unique e + response).
  final pollReason = invalidPollReason(event);
  if (pollReason != null) return pollReason;
  // NIP-64: chess kind 64 with syntactically valid PGN in content (the
  // relay MAY reject invalid PGN; move legality is the client's).
  final chessReason = invalidChessReason(event);
  if (chessReason != null) return chessReason;
  // NIP-90: DVM job well formed (request 5000-5999 with
  // i/output/param/bid/relays/p, result 6000-6999 = request+1000 with
  // coherent e/p/request, feedback 7000 with status; encrypted without
  // leaking i/param in clear). Runs before NIP-73, whose i is
  // different: the DVM one is the input.
  final dvmReason = invalidDvmReason(event);
  if (dvmReason != null) return dvmReason;
  return null;
}
