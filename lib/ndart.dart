/// ndart: a complete Nostr relay in Dart with SQLite storage.
///
/// Most users run the `ndart` executable (`dart install
/// ndart`). This library entry point exposes the pieces
/// needed to embed the relay in another Dart program: the
/// server itself ([RelayNostr]), its SQLite store
/// ([SqliteStore], optionally ChaCha20-encrypted through
/// [DatabaseEncryption]), the TOML configuration ([RelayConfig],
/// with its [parseToml] parser and the [resolverRutaConfig]
/// path lookup), the relay identity ([RelayIdentity]), and
/// the list of NIPs it declares in NIP-11 ([nipsSoportados]
/// plus the letter extensions in [extensionesNipSoportadas]).
///
/// See `example/main.dart` for a commented, runnable
/// embedding example.
library;

export 'sqlite_store.dart' show SqliteStore;
export 'database_encryption.dart'
    show DatabaseEncryption, DatabaseEncryptionException, DatabaseKeyProvider;
export 'relay_config.dart' show RelayConfig;
export 'identity.dart' show RelayIdentity;
export 'nips_soportados.dart' show nipsSoportados, extensionesNipSoportadas;
export 'relay.dart' show RelayNostr;
export 'relay_config.dart' show parseToml;
export 'ruta_config.dart' show resolverRutaConfig;
