/// ndart: a complete Nostr relay in Dart with SQLite storage.
///
/// Most users run the `ndart` executable (`dart install
/// ndart`). This library entry point exposes the pieces
/// needed to embed the relay in another Dart program: the
/// server itself ([RelayNostr]), its SQLite store
/// ([AlmacenSqlite]), the TOML configuration ([ConfigRelay],
/// with its [parsearToml] parser and the [resolverRutaConfig]
/// path lookup), the relay identity ([IdentidadRelay]), and
/// the list of NIPs it declares in NIP-11 ([nipsSoportados]
/// plus the letter extensions in [extensionesNipSoportadas]).
///
/// See `example/main.dart` for a commented, runnable
/// embedding example.
library;

export 'almacen_sqlite.dart' show AlmacenSqlite;
export 'config_relay.dart' show ConfigRelay;
export 'identidad.dart' show IdentidadRelay;
export 'nips_soportados.dart' show nipsSoportados, extensionesNipSoportadas;
export 'relay.dart' show RelayNostr;
export 'config_relay.dart' show parsearToml;
export 'ruta_config.dart' show resolverRutaConfig;
