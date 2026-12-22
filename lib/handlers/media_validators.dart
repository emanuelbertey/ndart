/// Third part of the event-shape validator chain: files,
/// imeta tags, video, photos, podcasts, gift wraps,
/// remote signing, legacy direct messages, wallet
/// connect, public channels, calendar events, live
/// activities and trust assertions. It returns the first
/// rejection reason, or null when the event passes every
/// check in this part.
library;

import '../file.dart';
import '../assertions.dart';
import '../wallet.dart';
import '../calendar.dart';
import '../channel.dart';
import '../live.dart';
import '../event.dart';
import '../remote_signing.dart';
import '../picture.dart';
import '../gift_wrap.dart';
import '../imeta.dart';
import '../direct_message.dart';
import '../podcast.dart';
import '../video.dart';

/// First rejection reason from this part of the chain, or
/// null if [event] passes every validator here.
///
/// The checks run in a fixed order and each one only
/// applies to its own kinds (or to its tag wherever it
/// appears), so an unrelated event passes through
/// untouched. Order matters where kinds or tags overlap:
/// NIP-94 file metadata (1063) first, then the NIP-92
/// `imeta` tag shape wherever it appears, so NIP-71
/// video (21/22/34235/34236) and NIP-68 photos (20) can
/// rely on each `imeta` already being well formed.
/// Next come NIP-F4 podcasts (10154/54/10064/10054),
/// NIP-59 seals and gift wraps (13/1059/21059; a loose
/// kind 13 seal is rejected here because publishing it
/// would reveal the real author), NIP-46 remote signing
/// (24133), NIP-04 legacy direct messages (4), NIP-47
/// wallet connect (13194/23194/23195/23196/23197),
/// NIP-28 public channels (40/41/42/43/44), NIP-52
/// calendar events (31922/31923/31924/31925) and NIP-53
/// live activities (30311/30312/30313/10312/1311).
/// NIP-85 trust assertions (30382-30385/10040) run last
/// in this part, before the generic NIP-73/NIP-24 checks
/// elsewhere in the chain, because the `k` tag of 30385
/// has no companion `i` tag and the `t` tag of 30382 is
/// a shared topic, not a hashtag. The detailed shape
/// rules live in each NIP's own validator; this function
/// only chains them.
/// With [devMode] (the executable's --dev flag only) the
/// gift wrap NIP-44 payload shape check is relaxed; see
/// invalidGiftWrapReason. Nothing else changes.
String? invalidMediaReason(Event event, {bool devMode = false}) {
  // NIP-94: file metadata kind 1063 well formed (url/m/x/ox required;
  // size/dim/magnet/i/thumb/fallback).
  final fileReason = invalidFileReason(event);
  if (fileReason != null) return fileReason;
  // NIP-92: imeta tag well formed wherever it appears (url + another
  // field, NIP-94 fields in shape, one imeta per URL).
  final imetaReason = invalidImetaReason(event);
  if (imetaReason != null) return imetaReason;
  // NIP-71: video 21/22/34235/34236 well formed (title, d on
  // addressables, video or HLS imeta variant, audio track,
  // text-track/segment/p/origin). Runs after NIP-92, which already
  // validated each imeta's shape.
  final videoReason = invalidVideoReason(event);
  if (videoReason != null) return videoReason;
  // NIP-68: picture kind 20 well formed (title, imeta with accepted
  // image m, annotate-user, loose m/x mirroring the imetas,
  // p/location/g). Runs after NIP-92, which already validated each
  // imeta's shape.
  final pictureReason = invalidPictureReason(event);
  if (pictureReason != null) return pictureReason;
  // NIP-F4: podcast 10154 (title/image/description, website, p authors
  // with role), episode 54 (title + audio with optional media type) and
  // lists 10064 authored / 10054 favorites without repeated items.
  // Cross-checking author 10154 against its 10064 is the client's, as
  // the spec asks.
  final podcastReason = invalidPodcastReason(event);
  if (podcastReason != null) return podcastReason;
  // NIP-59: seal 13 (empty tags) and gift wrap 1059/21059 (NIP-44
  // payload in valid shape + p recipient) well formed. The seal is an
  // inner layer: publishing it loose would reveal the real author, so
  // it does not enter over WebSocket.
  final giftWrapReason = invalidGiftWrapReason(
    event,
    allowInvalidPayload: devMode,
  );
  if (giftWrapReason != null) return giftWrapReason;
  if (event.kind == 13) {
    return 'invalid: sello kind 13 es capa interna del gift wrap, '
        'no se publica suelto (NIP-59)';
  }
  // NIP-46: remote signing kind 24133 well formed (a single p recipient
  // different from the author, NIP-44 content, no tags leaking
  // metadata). Ephemeral: broadcast only to its authenticated recipient
  // (see broadcastEvent) and not stored.
  final remoteSigningReason = invalidRemoteSigningReason(event);
  if (remoteSigningReason != null) return remoteSigningReason;
  // NIP-04: legacy direct message kind 4 well formed (a single p
  // recipient, optional previous e, content <base64>?iv=<base64>
  // without decrypting). Stored, but only served to authenticated
  // author/recipient (see broadcastEvent and the SQL gate), as the spec
  // warning asks.
  final dmReason = invalidDirectMessageReason(event);
  if (dmReason != null) return dmReason;
  // NIP-47: wallet (Wallet Connect) well formed: info 13194 public
  // replaceable; request 23194/response 23195/notifications 23196-23197
  // ephemeral encrypted (NIP-44 or legacy NIP-04 per encryption tag)
  // with a single p recipient. Broadcast only to its authenticated
  // recipient (see broadcastEvent) and not stored.
  final walletReason = invalidWalletReason(event);
  if (walletReason != null) return walletReason;
  // NIP-28: public channel 40/41/42/43/44 well formed (JSON
  // name/about/picture, e root/reply, hide e, mute p).
  final channelReason = invalidChannelReason(event);
  if (channelReason != null) return channelReason;
  // NIP-52: calendar 31922/31923/31924/31925 well formed (d+title,
  // start/end, D on 31923, a to the target kind, status).
  final calendarReason = invalidCalendarReason(event);
  if (calendarReason != null) return calendarReason;
  // NIP-53: live activity 30311/30312/30313 (d, status, starts/ends,
  // counts, relays, pinned, p participants with role and optional
  // proof), presence 10312 and chat 1311 tied by a tag to the activity
  // coordinate.
  final liveReason = invalidLiveReason(event);
  if (liveReason != null) return liveReason;
  // NIP-85: trust assertion 30382-30385 (d = subject, table results per
  // kind, NIP-73 k on 30385) and providers 10040 (kind:tag + pubkey +
  // relay, private encrypted NIP-44). Runs before NIP-73/24: the 30385
  // k has no companion i tag and the 30382 t is a shared topic, not a
  // hashtag.
  final assertionReason = invalidAssertionReason(event);
  if (assertionReason != null) return assertionReason;
  return null;
}
