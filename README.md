# ndart

A complete Nostr relay with two engines: **nostr+c**, a
relay written in C and loaded through FFI, runs by
default when its prebuilt binary is available for your
platform; the full **Dart + SQLite** relay in this
package is built in as the fallback (and can be forced
in the configuration). See [Engines](#engines).

- One small Dart file per event type / responsibility.
- Filtering runs in indexed SQL, not by scanning in Dart.
- Signature verification runs on a pool of isolates.
- Cold REQ read queries run on a pool of reader isolates,
  each with its own read-only SQLite connection (WAL);
  the writer and the hot reply cache stay on the main
  isolate.
- Everything adjustable lives in one `relay.toml` file.
- The relay generates its own identity keypair on first start
  (`relay_identidad.key`, owner-only permissions). Only the
  public key is ever exposed, in the NIP-11 document.

## Install

With the Dart SDK installed:

```sh
dart install ndart
ndart
```

(`dart install` is required instead of `dart pub global
activate` because the SQLite native library is delivered
through Dart build hooks, which global activation does not
run.)

From source:

```sh
git clone https://github.com/emanuelbertey/ndart
cd ndart
dart pub get
dart run bin/ndart.dart
```

## Usage

```sh
ndart [port] [sqlite-path] [identity-key-path]
```

Defaults: port `7777`, database `relay.db`, identity key
`relay_identidad.key`. The relay listens on `ws://0.0.0.0:<port>`
and serves its NIP-11 document over HTTP on the same port.
Which engine is running is printed at startup
(`engine: nostr+c (libnostrc, C)` or
`engine: dart (Dart + SQLite)`).

For a public `wss://` address, put your own TLS reverse proxy
in front of it and set your public URL in the config file.

## Engines

`[engine] name` in `relay.toml` (or the `NDART_ENGINE`
environment variable) selects the engine:

```toml
[engine]
name = "nostr+c"   # the default; or "dart"
```

- **`nostr+c`** (default) — the relay written in C,
  loaded through FFI. Nothing compiles on your machine:
  at build/install time the native-assets hook
  (`hook/build.dart`) reads `nostrc_binaries.yaml`,
  downloads the prebuilt libnostrc for your platform
  from the nostr-c GitHub releases, and verifies its
  sha256 against the value pinned in that manifest
  before bundling it — the same prebuilt-binary model
  as the sqlite3 package and the libsecp256k1 binary
  below. Prebuilt binaries: **linux-x64, linux-arm64,
  windows-x64, android-arm64**. There is no macOS
  binary yet (the C engine's kqueue backend is not
  done), so macOS runs the Dart engine.
- **`dart`** — the Dart + SQLite relay in this package,
  the one the rest of this README describes.

Startup never breaks over the engine choice: when
libnostrc is not available for the platform, the
download or hash check failed, or database encryption
is on (the C engine does not encrypt its store), the
executable falls back to the Dart engine and prints
why.

The two engines keep **separate data** and do not read
each other's events: nostr+c stores under
`<sqlite-path>.nostrc/` (`relay.db.nostrc/` with the
defaults), the Dart engine in the SQLite file.
Switching engines starts from the other engine's own
data. The relay identity key carries over, as do the
`[server]` icon, contact, public URL, admins,
`min_pow` and `private` settings (the `--dev` flag
forces `private` off in both engines); thread counts
stay at the C engine's own defaults. The `[server]`
name and description carry over only when written in
`relay.toml`: in the C engine a configured name is
fixed and wins over the NIP-86 `changerelayname` /
`changerelaydescription` RPC, so when they are not
written the C engine declares its own defaults and
that RPC applies (and persists in its data directory),
like in the Dart engine.

Honest limits of the C engine today:

- It declares its own supported NIPs in its NIP-11
  document; check that document for the exact list
  instead of assuming the Dart engine's.
- No at-rest encryption: `[database] encryption =
  "chacha20"` forces the Dart engine, with a startup
  warning.
- The interactive console (`help`, `ip_list`, ...) and
  the NIP-65/66 `auto_push` self-publication are
  Dart-engine features and do not run under nostr+c;
  `auto_push = true` under nostr+c prints a warning
  instead of publishing.
- The `[cache]`, `[limits]`, `[moderation]`,
  `ws_workers` and `[crypto]` settings apply to the
  Dart engine. The `ndart ban|unban|list` commands
  also operate on the Dart engine's SQLite database.

## Use as a library

You can also embed the relay in your own Dart program instead
of running the executable. Add the package to your
`pubspec.yaml`:

```yaml
dependencies:
  ndart: ^0.0.2
```

Then start the relay from code. This is the same relay the
`ndart` command runs, with the same `relay.toml`
configuration:

```dart
import 'dart:io';

import 'package:ndart/ndart.dart';

Future<void> main() async {
  // relay.toml is optional: without it, every setting keeps
  // its default value. Warnings list unknown keys or bad
  // values; a broken file never crashes the relay.
  final (config, warnings) = RelayConfig.load(
    path: File('relay.toml').existsSync() ? 'relay.toml' : null,
  );
  for (final warning in warnings) {
    stderr.writeln('config warning: $warning');
  }

  // The relay's own key pair, generated on first run and
  // stored with owner-only permissions. Only the public key
  // (npub) is ever exposed, in the NIP-11 document.
  final identity = RelayIdentity.loadOrCreate('relay_identidad.key');

  // Open (or create) the SQLite database holding all events.
  final store = SqliteStore.open('relay.db', config);

  final relay = RelayNostr(store, identity: identity, config: config);
  await relay.listen(port: 7777, host: '0.0.0.0');
  print('ndart listening on ws://localhost:${relay.port}');
  print('relay npub: ${identity.npub}');

  // Keep running until Ctrl+C, then shut down cleanly.
  await ProcessSignal.sigint.watch().first;
  await relay.stop();
}
```

The public entry point `package:ndart/ndart.dart` exports
`RelayNostr`, `NostrcEngine` (the C engine through FFI;
its `start` throws `NostrcEngineUnavailable` when no
libnostrc binary is bundled for the platform, so an
embedding app can fall back the same way the executable
does), `SqliteStore`, `RelayConfig`,
`RelayIdentity`, and the declared NIP lists
(`supportedNips`, `supportedNipExtensions`). A commented,
runnable version of this example lives in
[`example/main.dart`](example/main.dart), and there is one
small example per supported NIP under `example/nipXX/`.

## Configuration

Copy `relay.example.toml` to `relay.toml` next to where you run
the relay (or point the `RELAY_CONFIG` environment variable at
your file). It is read once at startup; edit and restart to
apply changes. Precedence: environment > `relay.toml` > defaults.

Sections:

- `[engine]` — which engine runs: `name = "nostr+c"`
  (the default, the C engine through FFI when its
  prebuilt binary is bundled for the platform) or
  `name = "dart"` (the Dart + SQLite engine). The
  `NDART_ENGINE` environment variable overrides it.
  See [Engines](#engines) for platforms, the automatic
  Dart fallback, and the C engine's honest limits.
- `[server]` — identity declared in NIP-11: name, software,
  version, description, icon/banner URLs, contact, public URL,
  extra admin pubkeys, minimum proof-of-work difficulty, and
  the isolate limits: `ws_workers = 8` (WebSocket isolates
  listening on the same port, main included; capped to the
  available cores at runtime, 0 or 1 = classic single
  isolate, in-memory/encrypted databases fall back to 1) and
  `sql_reader_workers = 0` (SQL reader isolates, disabled
  by default because the WS isolates read SQL themselves;
  set e.g. 8 in `relay.toml` to turn the pool back on,
  capped to cores at runtime). Each WS isolate
  serves its own clients end to end — IP from its socket,
  exact per-IP limits in RAM, REQ answered from its own
  read-only SQLite connection without hopping through the
  main isolate, outer Schnorr signature verified locally,
  own cuckoo/cache copies — and only writes travel to the
  main isolate, the single SQLite writer.
- `[cache]` — a memory budget in MB for each cache type
  (verification, groups, counts, prepared statements, output
  queue per connection, SQLite page cache). Each cache evicts
  its oldest entries (LRU by estimated bytes) independently.
  Defaults total 504 MB of shared caches; lower everything to
  ~128 MB or raise it to gigabytes by editing the numbers.
- `[limits]` — message size, subscriptions, filters, values
  per filter, query limit, tags per event, connections per IP
  and in total, rate limit, the global WebSocket upgrade
  (handshake) rate limit (`total_upgrade_burst = 1000`,
  `total_upgrades_per_second = 100` by default; raise them
  for a mass reconnect or a connection benchmark — with
  `ws_workers > 1` each shard owner holds its own bucket of
  that size for its IPs, so well-spread IPs see the value
  times the listening isolates, while one IP sees exactly
  one bucket), and reconnect cooldown after abuse.
- `[database]` — optional at-rest encryption of the SQLite
  file (see below), and `raw`: with `raw = true` each
  event's JSON is also stored pre-serialized so REQ
  replies read stored bytes instead of assembling them,
  at roughly double the events table on disk. The
  default `raw = false` stores nothing extra and
  assembles replies per query; turning it off clears
  the column on the next start. To reclaim the file
  space afterwards, set `vacuum = true` in the same
  section: the next start runs VACUUM once, reports
  the size before and after, and rewrites the line
  back to `vacuum = false` by itself. Writes group-commit:
  validated events collect for one frame
  (`write_frame_ms = 25` by default, a fixed 40 frames/s)
  and commit in a single transaction, or at once when
  `write_batch_max = 1000` events collect first; OK and
  broadcast run after the commit, so added latency is at
  most one frame. `write_frame_ms = 0` restores one
  transaction per event. Search indexing is deferred
  the same way: stored events queue in the database
  and the FTS index is fed in one batch every
  `fts_flush_seconds = 1` seconds or at
  `fts_flush_max = 10000` pending, whichever first, so
  a just-stored event can miss NIP-50 `search` for up
  to that long (every other filter sees it at once);
  `fts_flush_seconds = 0` indexes immediately per
  write. The queue persists, so a crash or shutdown
  loses no indexing. WAL checkpointing is deferred the
  same way: `wal_checkpoint_mb = 256` (default) lets the
  write-ahead log grow to that size and a background
  isolate checkpoints it PASSIVE, instead of SQLite's
  1,000-page autocheckpoint firing inside the writer's
  commit on almost every batch (measured 2026-12-20:
  commit was 97% of store time, ingest ~225-276/s
  disk-backed against 3,414/s on tmpfs). Durability is
  unchanged in class (`synchronous=NORMAL` syncs at
  checkpoint): a power cut can lose what is still only
  in the WAL, never corrupt the database.
  `wal_checkpoint_mb = 0` restores SQLite's default.
- `[crypto]` — `native_secp256k1 = true` (default) runs
  BIP-340 signing and verification in libsecp256k1 (the C
  library from Bitcoin Core) through FFI, when the
  prebuilt binary for the platform is bundled. Nothing
  compiles on your machine: at build/install time the
  native-assets hook (`hook/build.dart`) reads
  `native_binaries.yaml`, downloads the binary for the
  target platform from the ndart GitHub releases
  (linux-x64, linux-arm64, windows-x64, macos-arm64,
  macos-x64, android-arm64), and verifies its sha256
  against the value pinned in that manifest before using
  it — the same prebuilt-binary model as the sqlite3
  package. A platform without a binary, a failed
  download, or a hash mismatch falls back automatically
  to the pure Dart curve (fixed limbs in AOT, BigInt in
  JIT); the relay always starts. Set
  `native_secp256k1 = false` to force the Dart curve.
  The same binary carries yyjson: with
  `native_json = true` (default, same `[crypto]`
  section) a clean EVENT message is parsed in C and its
  fields arrive extracted; anything else uses the Dart
  JSON parse with its exact current rejections. The
  binaries are built by the `native.yml` GitHub Actions
  workflow from the pinned upstream tags and published
  to the `native-v1` release.
- `[publication]` — optional NIP-65/66 self-announcement.
- `[moderation]` — banned pubkeys (npub or hex), banned
  events (note or hex) and disallowed kinds, seeded into
  the NIP-86 lists at startup. Banned pubkeys can also
  live in a text file declared with
  `banlist = "banlist.txt"` (the `[policy]` section name
  works too): one npub or hex key per line, `#` comments
  and blank lines ignored, joined with the inline
  `banned_pubkeys`. A relative path resolves against the
  folder holding `relay.toml`. It is read once at startup
  (no hot-reload), a missing file or invalid line warns
  and is ignored, and removing a line later does not
  unban by itself — the entry persists in the database;
  unban from the console or CLI. The same lists are managed
  from the command line on the relay database:
  `ndart ban|unban <npub|hex> [db] [reason]`, `ndart list
  [db]`, `ndart help` (no command starts the relay).
  While it runs, the console on stdin (`help`, `ip_list`,
  `nip_list`, `stats [n]`, `npub_stats`, `ban_list`,
  `ban <id|npub>`, `unban <id|npub>`) shows the live
  session in memory; the 30-minute statistics records
  are kept in memory only, never printed or saved.
  `auto_push = false` (the default) means the relay publishes
  nothing outside. With `true`, it signs its relay list
  (kind 10002), self-monitoring (30166) and announcement
  (10166) events and sends them to the seed relays you list,
  at startup and every `interval_seconds`.

Example:

```toml
[engine]
name = "nostr+c"

[server]
name = "ndart"
description = "My relay"
url = "wss://relay.example.com"
ws_workers = 8
sql_reader_workers = 0

[cache]
verification_mb = 32
groups_mb = 128
counts_mb = 16
queries_mb = 32
cuckoo_mb = 8
prepared_mb = 16
output_queue_mb = 16
sqlite_mb = 256

[limits]
max_message = 131072
max_connections_per_ip = 100
reconnect_wait_seconds = 5

[publication]
auto_push = false
relays = ["wss://relay.example.com"]
interval_seconds = 3600
```

The full annotated example is `relay.example.toml`. Spanish
keys from 0.0.1 are still accepted as aliases; if a key
appears in both languages, the English one wins.

## Database encryption

Encryption is a Dart-engine feature: the nostr+c C
engine does not encrypt its store, so turning
encryption on makes the executable run the Dart engine
(with a startup warning) even when `[engine] name =
"nostr+c"`.

By default the SQLite file is plaintext. To encrypt it at
rest with ChaCha20-Poly1305, add to `relay.toml`:

```toml
[database]
encryption = "chacha20"
key_env = "NDART_DB_KEY"
```

At startup the executable asks for the passphrase on the
console (echo off; twice when the database is new or still
plaintext). For headless runs, put it in the environment
variable named by `key_env` instead and nothing is asked:

```sh
NDART_DB_KEY='your passphrase' ndart
```

The passphrase is never read from the TOML file or logged.
A new database is created encrypted, an existing plaintext
database is detected and encrypted in place automatically
(keeping its events), and every start needs the same
passphrase; a wrong one fails startup and leaves the file
untouched. Losing the passphrase means losing the
database; there is no recovery.

Cost, measured on this project (3,000 kind-1 events saved
one by one, alternating runs): saving is about 10% slower
encrypted (plaintext 333-436 events/s, encrypted 302-385
events/s, roughly 9-12%); queries showed no measurable
loss, and opening the database takes 80-210 ms longer,
once, to derive the key. For a home relay the bottleneck
stays signature verification, not the database.

Embedding apps pass the key from their own secure storage:

```dart
final store = SqliteStore.openEncrypted(
  'relay.db',
  DatabaseEncryption.fromProvider(() => secureStorage.read('db-key')),
  config: config,
);
```

Encryption comes from
[SQLite3MultipleCiphers](https://github.com/utelle/SQLite3MultipleCiphers)
(MIT license; the SQLite core inside it is public domain),
selected through the `sqlite3` package build hook
(`source: sqlite3mc` in `pubspec.yaml`). If you embed ndart
in your own app, add that same hook user define to your
app's `pubspec.yaml`, or opening an encrypted database
fails with a clear error instead of falling back to
plaintext.

## Supported NIPs

The Dart engine declares, in `supported_nips` (NIP-11),
86 numeric NIPs. The nostr+c engine declares its own
list in its NIP-11 document:

1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33,
34, 35, 36, 37, 38, 39, 40, 42, 43, 44, 45, 46, 47, 48, 49,
50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 64, 65,
66, 67, 68, 69, 70, 71, 72, 73, 75, 77, 78, 82, 84, 85, 86,
87, 88, 89, 90, 92, 94, 96, 98, 99

Plus these letter extensions, declared separately in
`supported_nip_extensions`:

5A, 7D, A0, A3, A4, B0, B7, C0, C7, CC, CD, F4

Notes:

- NIP-65/66 are served and validated always; the relay only
  announces itself to other relays when `auto_push = true`.
- A few NIPs (7, 8, 19, 21, 27, 44, 49, 55, 96) are client-side
  libraries included in the package: the relay stores and
  serves those events, but it never decrypts other people's
  messages and never sees private keys.
- Experimental NIPs are off by default and enabled one by
  one in `relay.toml` (`experimental = ["nip-0a"]` under
  `[server]`); only then are they served and declared.
  Today: NIP-0A PAKRR records for write relays (draft):
  kind 20007 signed packets plus a local `PUT`/`GET
  /<npub>` gateway. The nostrline DHT is not joined.
- Private kinds are gated by AUTH by default
  (`private = true` under `[server]` in `relay.toml`):
  served only to their authenticated owner/recipient.
  `private = false`, or running the executable with
  `--dev`, serves and accepts them without AUTH like
  relays that do not gate them; that is for development
  and fair benchmarking, not for a public relay.
  `--dev` goes one step further, and only `--dev` (there
  is no TOML key for it): a gift wrap (kind 1059/21059)
  whose content is not a valid NIP-44 v2 payload is
  accepted and stored anyway, so benchmark datasets with
  synthetic wraps measure fanout and private-kind queries
  over stored data instead of empty replies. Signature,
  id, the `p` recipient shape and every other validation
  stay on; `private = false` in `relay.toml` alone
  relaxes no validation at all.
- Any other kind is still accepted, stored and relayed as a
  generic signed event, following the regular / replaceable /
  ephemeral / addressable range rules.

## Tests

```sh
dart test
```

## License

MIT. See [LICENSE](LICENSE).
