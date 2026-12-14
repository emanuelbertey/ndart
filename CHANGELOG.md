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
- Code formatted and lint-clean under the core lint set
  pub.dev scores against.

## 0.0.1

- First release. Complete Nostr relay in Dart with SQLite storage.
- 86 numeric NIPs plus letter extensions declared in NIP-11.
- TOML configuration (`relay.toml`): identity, per-cache memory
  budgets, limits, and optional NIP-65/66 self-announcement
  (`auto_push`, off by default).
