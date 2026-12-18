/// Experimental NIPs, off by default and enabled one by
/// one from relay.toml:
///
/// ```toml
/// [server]
/// experimental = ["nip-0a"]
/// ```
///
/// An experimental NIP is only served and declared (NIP-11
/// `supported_nip_extensions`, plus an `experimental_nips`
/// list naming them) while it is listed there. Without the
/// key, or with an empty list, the relay behaves exactly as
/// before: nothing experimental is accepted or declared.
library;

/// The experimental NIPs this build knows how to enable,
/// by canonical name (uppercase, no `NIP-` prefix, the
/// same spelling as the letter extensions in
/// supported_nips.dart). `0A` is PAKRR records for write
/// relays (nostr-protocol/nips PR #2582, draft): see
/// pakrr.dart.
const knownExperimentalNips = {'0A'};

/// Normalizes an experimental name from relay.toml to its
/// canonical form: `nip-0a`, `NIP-0A`, `nip0a` and `0a`
/// all become `0A`. Returns null when the text is not a
/// plausible NIP name at all.
String? normalizeExperimentalName(String raw) {
  var name = raw.trim().toLowerCase();
  if (name.startsWith('nip-')) {
    name = name.substring(4);
  } else if (name.startsWith('nip')) {
    name = name.substring(3);
  }
  if (name.isEmpty || name.length > 8) return null;
  if (!RegExp(r'^[a-z0-9]+$').hasMatch(name)) return null;
  return name.toUpperCase();
}
