// Embedding the ndart relay in your own Dart program.
//
// Most people just install the executable instead:
//
//   dart install ndart
//   ndart
//
// This example shows the library route: start the same
// relay from code, with the same TOML configuration file
// the executable reads. Run it with:
//
//   dart run example/main.dart
//
// Then connect any Nostr client to ws://localhost:7777,
// or open http://localhost:7777 with an
// `Accept: application/nostr+json` header to read the
// NIP-11 relay information document. Stop it with Ctrl+C.

import 'dart:io';

// The public entry point of the package. It exports the
// relay server, the SQLite store, the TOML configuration,
// the relay identity, and the declared NIP list.
import 'package:ndart/ndart.dart';

Future<void> main() async {
  // Load relay.toml if it exists next to where you run
  // this. The file is optional: without it, every setting
  // keeps its default value. See relay.example.toml in
  // the repository for every available key (server name
  // and description, per-cache memory budgets, limits,
  // and the optional NIP-65/66 self-announcement).
  // `cargar` returns the configuration plus a list of
  // human-readable warnings (unknown keys, bad values);
  // a broken file never crashes the relay.
  final (config, warnings) = ConfigRelay.cargar(
    ruta: File('relay.toml').existsSync() ? 'relay.toml' : null,
  );
  for (final warning in warnings) {
    stderr.writeln('config warning: $warning');
  }

  // The relay has its own key pair, used to sign group
  // metadata and, only if you enable auto_push in the
  // TOML, its NIP-65/66 announcements. The private key is
  // generated on first run and stored in this file with
  // owner-only permissions; only the public key (npub)
  // is ever exposed, in the NIP-11 document.
  final identity = IdentidadRelay.cargarOCrear('relay_identidad.key');

  // Open (or create) the SQLite database. All events live
  // here; the configuration decides the page-cache budget.
  final store = AlmacenSqlite.abrir('relay.db', config);

  // Build the relay: store, identity, and configuration.
  // Everything else (connection caps, rate limits, cache
  // budgets, proof-of-work minimum) comes from the TOML.
  final relay = RelayNostr(store, identidad: identity, config: config);

  // Start listening. The relay speaks plain ws://; put
  // your own TLS reverse proxy in front of it for wss://
  // and declare the public address as [server] url in
  // relay.toml so announcements point at the right place.
  await relay.escuchar(puerto: 7777, host: '0.0.0.0');

  // From here on, clients can publish and query events.
  // Print what this relay declares in NIP-11: 86 numeric
  // NIPs plus the letter extensions.
  print('ndart listening on ws://localhost:${relay.puerto}');
  print('relay npub: ${identity.npub}');
  print('declared NIPs: ${nipsSoportados.length} numeric, '
      '${extensionesNipSoportadas.length} extensions');

  // Keep running until Ctrl+C, then shut down cleanly:
  // close client connections and the verification pool.
  await ProcessSignal.sigint.watch().first;
  print('shutting down...');
  await relay.detener();
}
