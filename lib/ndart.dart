/// ndart: a complete Nostr relay in Dart with SQLite storage.
///
/// Most users run the `ndart` executable (`dart install
/// ndart`). This library entry point exposes the pieces
/// needed to embed the relay in another Dart program: the
/// server itself ([RelayNostr], or the nostr+c C engine
/// through [NostrcEngine] when its prebuilt binary is
/// bundled for the platform), its SQLite store
/// ([SqliteStore], optionally ChaCha20-encrypted through
/// [DatabaseEncryption]), the TOML configuration ([RelayConfig],
/// with its [parseToml] parser and the [resolveConfigPath]
/// path lookup), the relay identity ([RelayIdentity]), and
/// the list of NIPs it declares in NIP-11 ([supportedNips]
/// plus the letter extensions in [supportedNipExtensions]).
///
/// See `example/main.dart` for a commented, runnable
/// embedding example.
library;

export 'sqlite_store.dart' show SqliteStore;
export 'database_encryption.dart'
    show
        DatabaseEncryption,
        DatabaseEncryptionException,
        DatabaseKeyProvider,
        isPlaintextDatabaseFile;
export 'passphrase_prompt.dart' show databasePassphrase, databaseFileExists;
export 'relay_config.dart' show RelayConfig;
export 'identity.dart' show RelayIdentity;
export 'supported_nips.dart' show supportedNips, supportedNipExtensions;
export 'experimental.dart'
    show knownExperimentalNips, normalizeExperimentalName;
export 'pakrr.dart'
    show
        PakrrRejection,
        PakrrStore,
        PakrrTxtRecord,
        buildPakrrDnsPacket,
        pakrrKind,
        pakrrWriteRelays,
        parsePakrrTxtRecords;
export 'relay.dart' show RelayNostr;
export 'console.dart' show RelayConsole, attachRelayConsole, consoleHelp;
export 'relay_publication.dart' show RelayPublication;
export 'session_stats.dart' show SessionStats, StatsRecord;
export 'relay_config.dart' show parseToml;
export 'config_path.dart' show resolveConfigPath;
export 'nostrc_engine.dart'
    show
        NostrcEngine,
        NostrcEngineUnavailable,
        NostrcThreadsUsed,
        attachNostrcConsole;
