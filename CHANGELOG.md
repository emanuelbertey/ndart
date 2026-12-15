# Changelog

## 0.0.2

- TOML configuration keys are now in English (`[server]`,
  `[limits]`, `[publication]`, `verification_mb`,
  `max_message`, `interval_seconds`, ...). The Spanish keys
  from 0.0.1 are still accepted as aliases; when a key
  appears in both languages, the English one wins.
- The annotated example is now `relay.example.toml`.
- Install with `dart install ndart` (SQLite build hooks).
- Commented embedding example in `example/main.dart` and a
  public library entry point, `package:ndart/ndart.dart`.
  The README now shows library usage as well as the
  executable.
- Full English documentation across `lib/` and `bin/`
  (alongside the original Spanish comments), plus one
  commented example folder per supported NIP under
  `example/nipXX/`, one file per kind.
- Code formatted and lint-clean under the core lint set
  pub.dev scores against.
- Hardening and speed work, each measured against a
  simulated-user bench: own WebSocket framing with caps on
  assembled message size and fragment count, ping-flood
  rate limiting, JSON nesting-depth caps on messages and
  inside event content/tags, exact-duplicate fast path
  with a bounded event chain, secondary signature checks
  (delegation and embedded events) moved to the
  verification pool, repeated-tag deduplication before
  indexing, batched NIP-40 expiration purge, UTF-8-once
  live diffusion, REQ results read from SQLite as bytes,
  and multi-filter COUNT answered in SQL without
  materializing tag id lists (10 filters: ~744 ms to
  ~4 ms in the bench).

## 0.0.1

- First release. Complete Nostr relay in Dart with SQLite storage.
- 86 numeric NIPs plus letter extensions declared in NIP-11.
- TOML configuration (`relay.toml`): identity, per-cache memory
  budgets, limits, and optional NIP-65/66 self-announcement
  (`auto_push`, off by default).
