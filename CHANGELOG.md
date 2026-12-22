# Changelog

## 0.1.0 - 2026-12-21

- nostr+c engine by default: `[engine] name =
  "nostr+c"` (the new default; `NDART_ENGINE`
  overrides) runs the nostr+c relay written in C
  through FFI (`lib/nostrc_engine.dart`, serve in its
  own isolate, stop from the main isolate) when the
  prebuilt libnostrc binary for the platform was
  downloaded and sha256-verified at build time by
  `hook/build.dart` from `nostrc_binaries.yaml`
  (linux-x64, linux-arm64, windows-x64, android-arm64;
  no macOS binary yet — no kqueue backend — so macOS
  uses Dart). `name = "dart"` forces the Dart +
  SQLite engine. When libnostrc is unavailable or
  database encryption is on (the C engine does not
  encrypt its store), startup falls back to the Dart
  engine with a printed warning and never breaks.
  The engines keep separate data (nostr+c under
  `<sqlite path>.nostrc/`); the identity key and the
  `[server]` icon/contact/url/admins/min_pow/private
  settings carry over, thread counts stay at the C
  engine's defaults, `--dev` forces private events
  off in both. The `[server]` name/description carry
  over only when written in `relay.toml` (in the C
  engine a configured name wins over the NIP-86
  `changerelayname` RPC, so the built-in defaults are
  not passed and that RPC keeps working). Honest
  limits:
  the interactive console and the NIP-65/66
  `auto_push` publication are Dart-engine features
  and do not run under nostr+c (`auto_push = true`
  there warns instead of publishing), and the
  `[cache]`/`[limits]`/`[moderation]`/`ws_workers`
  settings apply to the Dart engine.

- A client cutting during the WebSocket handshake no
  longer spams the WS worker error port: the 101 write
  failure is delivered asynchronously by dart:io
  (Windows errno 10053), so `WsConnection.accept` now
  listens to `socket.done` before writing, awaits the
  flush inside its try (a dead peer returns null), and
  destroys the socket on any handshake failure.

- Whole package formatted with `dart format` and
  `dart analyze` clean: raising the SDK floor to
  `^3.10.0` for the native-assets hooks switched the
  formatter to the tall style, so every file is
  reformatted in that style (no behavior change), the
  two `unnecessary_non_null_assertion` warnings are
  removed, and leading test doc comments that dangled
  without a `library` directive are plain comments.

- WebSocket multi-isolate: `[server] ws_workers = 8`
  (default; total listening isolates, main included,
  capped to cores at runtime, 0/1 = classic single
  isolate, in-memory/encrypted databases fall back to
  1). Each WS isolate accepts on the shared port and
  serves its clients end to end: IP read from its own
  socket, per-IP admission exact in RAM on the shard
  owner (IP hash), REQ/COUNT/NEG/AUTH/CLOSE answered
  from its own read-only SQLite connection — reads
  never hop through the main isolate — outer Schnorr
  signature verified locally, own hot/group/management
  caches and cuckoo copies (cache MB budgets split
  across listeners), broadcast delivered locally with
  the same private/group gates. Only EVENT writes
  travel to the main isolate, the single SQLite
  writer, which keeps validation order, stores, and
  announces accepted events and management changes
  back to the workers. Plain HTTP on a worker proxies
  to the main isolate. `[server] sql_reader_workers
  = 0` is the new default: the reader pool code stays
  but is disabled, since the WS isolates already read
  SQL themselves; writing e.g. 8 in relay.toml turns
  it back on (capped to cores). The main
  verification pool is capped to 1 while workers run.
  New keys are English only, no Spanish aliases.

- Cuckoo filters in RAM for known event ids and banned
  pubkeys (`[cache] cuckoo_mb = 8`, split evenly): 16-bit
  fingerprints in buckets of 4, keyed by the id/pubkey
  bytes themselves with no re-hashing. No match means
  definitely absent, so new events skip the SQLite
  duplicate check and non-banned pubkeys skip the set
  lookup; a match verifies exactly as before, so a
  false positive (~0.005% measured) never rejects a new
  event or bans anyone, and a banned pubkey never
  escapes. Filled from the database on first use, kept
  current on save/ban/unban; a saturated filter matches
  everything and behavior degrades to the database.

- One-shot startup VACUUM: `[database] vacuum = true`
  (Spanish alias `vaciar`, default false) rebuilds the
  database file once at startup, after migrations, to
  reclaim free pages (for example after turning `raw`
  off), prints the size before and after, and rewrites
  the line back to `vacuum = false` in relay.toml so
  the next start is normal. A failed VACUUM leaves the
  flag true for a retry; an unwritable TOML only warns.

- Reader isolate pool for REQ queries: a cold reply with
  a total limit of 32 or more runs on a reader isolate
  with its own read-only SQLite connection (WAL admits
  many readers; the single writer stays on the main
  isolate), so concurrent connections assemble their
  JSON in parallel instead of serializing behind each
  other. The hot reply cache is still checked first on
  the main isolate, small replies stay there, and every
  fallback (in-memory or encrypted database, full queue,
  dead reader) answers on the main isolate exactly as
  before. The sqlite_mb page-cache budget is now split
  across the main and reader connections. Measured cold
  with 8 connections asking at once: latest_100
  ~380 -> ~320, latest_500 ~1,900 -> ~1,390 and tag
  ~465 -> ~385 us/query; a single connection pays the
  isolate round trip instead (latest_100 ~360 -> ~430).

- The pre-serialized `raw` event JSON column is now
  opt-in: `[database] raw = false` is the default (no
  extra copy stored, replies assemble the JSON per
  query, no backfill); `raw = true` (Spanish alias
  `crudo`) stores each event's JSON pre-serialized at
  insert and backfills older databases, trading roughly
  double the events table on disk for faster REQ
  replies. Turning it back off clears the column on the
  next start; a manual VACUUM reclaims the file space.

- Private-events switch for development and fair
  benchmarking: `[server] private = true` (the default)
  keeps private kinds (DMs, gift wraps, app data,
  drafts, remote signing, wallet) behind NIP-42 AUTH as
  before; `private = false` (Spanish alias `privado`)
  serves, counts, reconciles, broadcasts and accepts
  them without AUTH, like relays that do not gate them.
  The executable flag `--dev` forces `private = false`
  whatever the TOML says and prints a startup warning.
  A public relay should keep it true.

- Banlist text file from relay.toml: `banlist = "banlist.txt"`
  under `[moderation]` (or `[policy]`, Spanish key alias
  `lista_baneados`) reads one banned pubkey per line (npub
  or hex, `#` comments, blank lines ignored), joined with
  the inline `banned_pubkeys` and seeded into the NIP-86
  list at startup. Relative paths resolve against the
  folder holding relay.toml; read once at startup, no
  hot-reload; missing file or invalid lines warn and are
  ignored.

- Moderation from relay.toml and the command line:
  `[moderation]` with `banned_pubkeys` (npub or hex),
  `banned_events` (note or hex) and `disallowed_kinds`
  seeds the NIP-86 lists at startup (Spanish aliases
  `[moderacion]`, `baneados`, ...; invalid entries warn
  and are ignored). New CLI commands on the same SQLite
  database: `ndart ban|unban <npub|hex> [db] [reason]`,
  `ndart list [db]`, `ndart help`; no command still
  starts the relay as before. While the relay runs, an
  interactive console on stdin (`help`, `ip_list`,
  `nip_list`, `stats [n]`, `npub_stats`, `ban_list`,
  `ban <id|npub>`, `unban <id|npub>`) shows the live
  session; the 30-minute statistics are no longer
  printed automatically, they are recorded in memory
  only and read with `stats`.

- Console statistics line every 30 minutes: total stored
  events, events added since the previous line and the
  count of distinct connected IPs (never the addresses).
  Console only, nothing in NIP-11; prints even with no
  clients, and a failing count skips the line.
- Experimental NIPs behind a TOML switch, off by default:
  `experimental = ["nip-0a"]` under `[server]` (Spanish
  alias `experimentales`; names normalize, unknown names
  warn and are ignored). An experimental NIP is served
  and declared in NIP-11 only while listed. First one:
  NIP-0A PAKRR records for write relays (draft,
  nostr-protocol/nips PR #2582): kind 20007 signing
  envelopes validated and stored, plus a local gateway
  (`PUT`/`GET /<npub>`, newest signed packet per pubkey
  in SQLite). The nostrline DHT itself is not joined.
- Signature verification about 24% faster: GLV
  endomorphism in the secp256k1 point multiplication.
- Whole package formatted with `dart format` (the 0.0.3
  publish lost pub.dev points over unformatted files).

## 0.0.3

- All file, class, function and member names are now in
  English, and the documentation in `lib/` and `bin/` is
  English only (the Spanish blocks are gone). This is a
  breaking rename for library users: there are no Spanish
  aliases. Protocol strings, TOML keys and rejection
  messages are unchanged.
- Real client IP behind a local reverse proxy:
  `X-Forwarded-For` is honored only when the connection
  comes from loopback, so the per-IP connection cap
  applies per visitor instead of being shared by everyone
  behind the proxy (which made new connections fail with
  429 once the shared cap filled).
- Events whose signature was already verified are
  recognized by the id+sig cache and no longer go back to
  the verification pool.
- A broad or public-only REQ from an anonymous client is
  now served silently, with no AUTH challenge and no
  `auth` EOSE hint (the hint is optional in NIP-67).
  Auditors such as nostr.watch read any AUTH challenge as
  "this relay requires auth" and skipped their other
  suites. The challenge and hint remain when private
  kinds are requested explicitly, and private events are
  still never served to anonymous clients.
- Optional ChaCha20-Poly1305 encryption of the SQLite
  database at rest, through SQLite3MultipleCiphers (MIT;
  selected with the `sqlite3` hook `source: sqlite3mc` in
  pubspec.yaml, so the bundled SQLite build changes for
  everyone while plaintext databases keep working as
  before). Off by default: enable it with
  `[database] encryption = "chacha20"` in relay.toml. The
  executable then asks for the passphrase on the console
  at startup (twice for a new database, once to reopen),
  or reads it from the environment variable named by
  `key_env` (default `NDART_DB_KEY`) when that is set;
  the passphrase is never stored in the TOML file or
  logs. Embedding apps use `SqliteStore.openEncrypted`
  with a `DatabaseEncryption` key or key provider. An
  existing plaintext database is detected and encrypted
  in place on the first encrypted startup, preserving its
  events (`--migrate-plaintext-database` remains
  available); a wrong or missing passphrase fails clearly
  and touches nothing. Measured cost: about 10% slower
  saving events, no measurable loss on queries.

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
