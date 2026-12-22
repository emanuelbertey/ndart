/// The nostr+c relay engine (written in C) through FFI,
/// when the prebuilt libnostrc binary for this platform
/// was downloaded and sha256-verified by hook/build.dart
/// (see nostrc_binaries.yaml). Nothing is compiled on
/// the user's machine: the hook fetches a release binary
/// from GitHub, checks its sha256 against the manifest,
/// and only then bundles it as a code asset. When no
/// binary exists for the platform (macOS today: the C
/// engine has no kqueue backend yet), the download
/// fails, or the hash does not match, this asset is
/// simply absent, [NostrcEngine.start] throws
/// [NostrcEngineUnavailable], and the executable runs
/// the Dart + SQLite engine instead. Startup never
/// breaks over the engine choice.
///
/// Threading: `nostrc_serve` blocks until stopped, so
/// it runs in its own isolate; `nostrc_stop`,
/// `nostrc_event_count` and `nostrc_threads_used` are
/// called from the main isolate on the same handle
/// (the C API is built for stop-from-another-thread).
/// The option strings stay allocated until
/// [NostrcEngine.close], so the C side may keep the
/// pointers for the relay's whole life; they are zeroed
/// before being freed, the identity key included.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

// The code asset hook/build.dart may provide. When it
// does not, calling any of these throws, which
// NostrcEngine.start turns into NostrcEngineUnavailable.
//
// The C API (include/nostrc.h in the nostr-c repo):
//
//   typedef struct {
//     int net, verify, write, query, fanout;
//   } nostrc_threads;              // 0 = engine default
//   typedef struct {
//     nostrc_threads threads;
//     const char *identity_key_hex;
//     const char *public_url;
//     const char *admins_csv;
//     int min_pow;
//     const char *name;
//     const char *description;
//     const char *icon_url;
//     const char *contact;
//     int private_events;
//   } nostrc_options;
//   nostrc_relay *nostrc_open_options(const char *data_dir,
//                                     int port,
//                                     const nostrc_options *options);
//   int  nostrc_serve(nostrc_relay *r);  // blocks until stop
//   void nostrc_stop(nostrc_relay *r);
//   void nostrc_close(nostrc_relay *r);
//   long nostrc_event_count(nostrc_relay *r);
//   void nostrc_threads_used(nostrc_relay *r, nostrc_threads *out);

final class _NostrcThreads extends Struct {
  @Int32()
  external int net;
  @Int32()
  external int verify;
  @Int32()
  external int write;
  @Int32()
  external int query;
  @Int32()
  external int fanout;
}

final class _NostrcOptions extends Struct {
  external _NostrcThreads threads;
  external Pointer<Utf8> identityKeyHex;
  external Pointer<Utf8> publicUrl;
  external Pointer<Utf8> adminsCsv;
  @Int32()
  external int minPow;
  external Pointer<Utf8> name;
  external Pointer<Utf8> description;
  external Pointer<Utf8> iconUrl;
  external Pointer<Utf8> contact;
  @Int32()
  external int privateEvents;
  @Int32()
  external int devMode;
}

@Native<Pointer<Void> Function(Pointer<Utf8>, Int32, Pointer<_NostrcOptions>)>(
  symbol: 'nostrc_open_options',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external Pointer<Void> _openOptionsNative(
  Pointer<Utf8> dataDir,
  int port,
  Pointer<_NostrcOptions> options,
);

@Native<Int32 Function(Pointer<Void>)>(
  symbol: 'nostrc_serve',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external int _serveNative(Pointer<Void> relay);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'nostrc_stop',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external void _stopNative(Pointer<Void> relay);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'nostrc_close',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external void _closeNative(Pointer<Void> relay);

@Native<Long Function(Pointer<Void>)>(
  symbol: 'nostrc_event_count',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external int _eventCountNative(Pointer<Void> relay);

@Native<Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32)>(
  symbol: 'nostrc_console_command',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external int _consoleNative(
  Pointer<Void> relay,
  Pointer<Utf8> line,
  Pointer<Utf8> out,
  int outCap,
);

@Native<Void Function(Pointer<Void>, Pointer<_NostrcThreads>)>(
  symbol: 'nostrc_threads_used',
  assetId: 'package:ndart/nostrc_engine.dart',
)
external void _threadsUsedNative(
  Pointer<Void> relay,
  Pointer<_NostrcThreads> out,
);

// Explicit libnostrc file next to the executable wins
// over the bundled code asset: a shipped bundle can
// carry ONE clearly named libnostrc.dll/.so beside the
// exe instead of the sha256-named native-asset copies.
// NDART_LIBNOSTRC overrides the path. When no such
// file exists, the @Native code asset above is used
// exactly as before.
typedef _OpenFn =
    Pointer<Void> Function(Pointer<Utf8>, int, Pointer<_NostrcOptions>);
typedef _ServeFn = int Function(Pointer<Void>);
typedef _VoidFn = void Function(Pointer<Void>);
typedef _CountFn = int Function(Pointer<Void>);
typedef _ThreadsFn = void Function(Pointer<Void>, Pointer<_NostrcThreads>);
typedef _ConsoleFn =
    int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int);

class _ExplicitLib {
  _ExplicitLib(
    this.open,
    this.serve,
    this.stop,
    this.close,
    this.eventCount,
    this.threadsUsed,
    this.console,
  );
  final _OpenFn open;
  final _ServeFn serve;
  final _VoidFn stop;
  final _VoidFn close;
  final _CountFn eventCount;
  final _ThreadsFn threadsUsed;
  final _ConsoleFn? console;
}

_ExplicitLib? _explicit;
bool _explicitTried = false;

_ExplicitLib? _explicitLib() {
  if (_explicitTried) return _explicit;
  _explicitTried = true;
  final name = Platform.isWindows
      ? 'libnostrc.dll'
      : Platform.isMacOS
      ? 'libnostrc.dylib'
      : 'libnostrc.so';
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final candidates = <String>[
    if (Platform.environment['NDART_LIBNOSTRC'] case final p? when p.isNotEmpty)
      p,
    '$exeDir${Platform.pathSeparator}$name',
    '$exeDir${Platform.pathSeparator}..${Platform.pathSeparator}'
        'lib${Platform.pathSeparator}$name',
    '${Directory.current.path}${Platform.pathSeparator}$name',
  ];
  for (final path in candidates) {
    if (!File(path).existsSync()) continue;
    try {
      final lib = DynamicLibrary.open(path);
      _explicit = _ExplicitLib(
        lib.lookupFunction<
          Pointer<Void> Function(Pointer<Utf8>, Int32, Pointer<_NostrcOptions>),
          _OpenFn
        >('nostrc_open_options'),
        lib.lookupFunction<Int32 Function(Pointer<Void>), _ServeFn>(
          'nostrc_serve',
        ),
        lib.lookupFunction<Void Function(Pointer<Void>), _VoidFn>(
          'nostrc_stop',
        ),
        lib.lookupFunction<Void Function(Pointer<Void>), _VoidFn>(
          'nostrc_close',
        ),
        lib.lookupFunction<Long Function(Pointer<Void>), _CountFn>(
          'nostrc_event_count',
        ),
        lib.lookupFunction<
          Void Function(Pointer<Void>, Pointer<_NostrcThreads>),
          _ThreadsFn
        >('nostrc_threads_used'),
        _consoleLookup(lib),
      );
      return _explicit;
    } catch (_) {
      // Present but unloadable: fall through to the
      // bundled code asset rather than crashing.
      return null;
    }
  }
  return null;
}

_ConsoleFn? _consoleLookup(DynamicLibrary lib) {
  try {
    return lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32),
      _ConsoleFn
    >('nostrc_console_command');
  } catch (_) {
    return null;
  }
}

Pointer<Void> _openOptions(
  Pointer<Utf8> d,
  int port,
  Pointer<_NostrcOptions> o,
) => _explicitLib()?.open(d, port, o) ?? _openOptionsNative(d, port, o);
int _serve(Pointer<Void> r) => _explicitLib()?.serve(r) ?? _serveNative(r);
void _stop(Pointer<Void> r) =>
    _explicitLib() != null ? _explicit!.stop(r) : _stopNative(r);
void _close(Pointer<Void> r) =>
    _explicitLib() != null ? _explicit!.close(r) : _closeNative(r);
int _eventCount(Pointer<Void> r) =>
    _explicitLib()?.eventCount(r) ?? _eventCountNative(r);
void _threadsUsed(Pointer<Void> r, Pointer<_NostrcThreads> out) =>
    _explicitLib() != null
    ? _explicit!.threadsUsed(r, out)
    : _threadsUsedNative(r, out);

/// Thrown by [NostrcEngine.start] when the nostr+c
/// engine cannot run here: no libnostrc binary bundled
/// for this platform, or the C side refused to open
/// (data directory, port). The caller falls back to
/// the Dart engine; [reason] is fit to print.
class NostrcEngineUnavailable implements Exception {
  NostrcEngineUnavailable(this.reason);

  /// Why the C engine is unavailable, for the startup
  /// warning that announces the Dart fallback.
  final String reason;

  @override
  String toString() => reason;
}

/// The thread counts the C engine actually runs with,
/// after its own defaults (cores) are applied.
typedef NostrcThreadsUsed = ({
  int net,
  int verify,
  int write,
  int query,
  int fanout,
});

/// A running nostr+c relay: opened on the main isolate,
/// serving in its own isolate, stopped from the main
/// isolate. Start it with [NostrcEngine.start], stop
/// it with [stop], then release it with [close].
class NostrcEngine {
  NostrcEngine._(
    this.dataDir,
    this.port,
    this._handle,
    this._allocations,
    this._serveDone,
  );

  /// Directory the C engine stores its data in.
  final String dataDir;

  /// Port the C engine listens on.
  final int port;

  final Pointer<Void> _handle;

  /// Native allocations (options struct + strings) kept
  /// alive until [close]; zeroed before freeing.
  final List<Pointer<NativeType>> _allocations;

  final Future<int> _serveDone;
  bool _stopped = false;
  bool _closed = false;

  /// Opens the C engine on [dataDir] (created by the C
  /// side when missing) listening on [port], and starts
  /// serving in a separate isolate. Thread counts are
  /// left at the engine's own defaults. Null or empty
  /// optional strings are passed as NULL. Throws
  /// [NostrcEngineUnavailable] when libnostrc is absent
  /// for this platform or the open fails; nothing is
  /// left running in that case.
  static Future<NostrcEngine> start({
    required String dataDir,
    required int port,
    String? identityKeyHex,
    String? publicUrl,
    List<String> admins = const [],
    int minPow = 0,
    String? name,
    String? description,
    String? iconUrl,
    String? contact,
    bool privateEvents = true,
    bool devMode = false,
  }) async {
    final allocations = <Pointer<NativeType>>[];
    Pointer<Utf8> text(String? value) {
      if (value == null || value.isEmpty) return nullptr;
      final pointer = value.toNativeUtf8();
      allocations.add(pointer);
      return pointer;
    }

    void release() => _releaseAllocations(allocations);

    final dataDirPointer = text(dataDir);
    final options = calloc<_NostrcOptions>();
    allocations.add(options);
    // calloc zeroes the struct: every thread count 0 =
    // the engine's own default from the core count.
    options.ref.identityKeyHex = text(identityKeyHex);
    options.ref.publicUrl = text(publicUrl);
    options.ref.adminsCsv = text(admins.join(','));
    options.ref.minPow = minPow;
    options.ref.name = text(name);
    options.ref.description = text(description);
    options.ref.iconUrl = text(iconUrl);
    options.ref.contact = text(contact);
    options.ref.privateEvents = privateEvents ? 1 : 0;
    options.ref.devMode = devMode ? 1 : 0;

    final Pointer<Void> handle;
    try {
      handle = _openOptions(dataDirPointer, port, options);
    } catch (e) {
      // No code asset for this platform (or it failed to
      // load): unavailable, never a crash.
      release();
      // Keep the printed reason to one short line; the
      // raw FFI error is a multi-line asset dump.
      final detail = e.toString().split('\n').first;
      throw NostrcEngineUnavailable(
        'libnostrc is not available for this platform '
        '(${detail.length > 140 ? '${detail.substring(0, 140)}...' : detail})',
      );
    }
    if (handle == nullptr) {
      release();
      throw NostrcEngineUnavailable(
        'nostrc_open_options failed for data dir "$dataDir" '
        'on port $port',
      );
    }

    // nostrc_serve blocks until nostrc_stop: its own
    // isolate, reporting the serve return code (or -1
    // when the call itself threw) when it comes back.
    final done = Completer<int>();
    final results = ReceivePort();
    final errors = ReceivePort();
    results.listen((message) {
      if (!done.isCompleted) done.complete(message as int);
    });
    errors.listen((message) {
      if (!done.isCompleted) done.complete(-1);
    });
    try {
      await Isolate.spawn(
        _serveEntry,
        (results.sendPort, handle.address),
        onError: errors.sendPort,
        errorsAreFatal: false,
      );
    } catch (e) {
      try {
        _stop(handle);
        _close(handle);
      } catch (_) {
        // Best effort cleanup on a failed start.
      }
      release();
      throw NostrcEngineUnavailable(
        'could not start the nostr+c serve isolate ($e)',
      );
    }
    // Open ports would keep the process alive after
    // shutdown; close them once serving has ended.
    unawaited(
      done.future.whenComplete(() {
        results.close();
        errors.close();
      }),
    );
    return NostrcEngine._(dataDir, port, handle, allocations, done.future);
  }

  /// Runs one operator console command in the C engine
  /// (help, ip_list, nip_list, stats, npub_stats,
  /// ban_list, ban, unban, clear) and returns its reply.
  String consoleCommand(String line) {
    final linePtr = line.toNativeUtf8();
    final out = calloc<Uint8>(65536).cast<Utf8>();
    try {
      final fn = _explicitLib()?.console;
      if (_explicitLib() != null && fn == null) {
        return 'console: libnostrc is older than the console API; '
            'update libnostrc';
      }
      final n = fn != null
          ? fn(_handle, linePtr, out, 65536)
          : _consoleNative(_handle, linePtr, out, 65536);
      return out.toDartString(length: n);
    } finally {
      calloc.free(linePtr);
      calloc.free(out);
    }
  }

  /// Events stored by the C engine right now.
  int get eventCount => _eventCount(_handle);

  /// Thread counts the C engine resolved its defaults to.
  NostrcThreadsUsed get threadsUsed {
    final out = calloc<_NostrcThreads>();
    try {
      _threadsUsed(_handle, out);
      return (
        net: out.ref.net,
        verify: out.ref.verify,
        write: out.ref.write,
        query: out.ref.query,
        fanout: out.ref.fanout,
      );
    } finally {
      calloc.free(out);
    }
  }

  /// Completes with the `nostrc_serve` return code when
  /// serving ends (after [stop], or on its own).
  Future<int> get serveDone => _serveDone;

  /// Asks the C engine to stop serving (from the main
  /// isolate, as the C API expects) and waits for the
  /// serve isolate to come back. Returns false when it
  /// did not come back within [timeout]; the caller may
  /// still [close] and exit.
  Future<bool> stop({Duration timeout = const Duration(seconds: 10)}) async {
    if (!_stopped) {
      _stopped = true;
      _stop(_handle);
    }
    try {
      await _serveDone.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  /// Releases the C relay and the native option strings
  /// (zeroed first, identity key included). Call after
  /// [stop]; safe to call twice.
  void close() {
    if (_closed) return;
    _closed = true;
    _close(_handle);
    _releaseAllocations(_allocations);
  }
}

/// Serve-isolate entry: the blocking C call, then the
/// return code back to the main isolate.
void _serveEntry((SendPort, int) args) {
  final (results, address) = args;
  try {
    results.send(_serve(Pointer.fromAddress(address)));
  } catch (_) {
    results.send(-1);
  }
}

/// Frees the native allocations, wiping them first so
/// the identity key copy does not linger in freed
/// native memory.
void _releaseAllocations(List<Pointer<NativeType>> allocations) {
  for (final pointer in allocations) {
    final bytes = pointer.cast<Uint8>();
    var length = sizeOf<_NostrcOptions>();
    if (pointer is Pointer<Utf8>) {
      length = 0;
      while (bytes[length] != 0) {
        length++;
      }
    }
    bytes.asTypedList(length).fillRange(0, length, 0);
    calloc.free(pointer);
  }
  allocations.clear();
}

/// Attaches the operator console to stdin lines for a
/// running nostr+c [engine]; replies go to stdout.
/// Only attach when stdin is a terminal.
StreamSubscription<String> attachNostrcConsole(
  NostrcEngine engine, {
  Stream<List<int>>? input,
  void Function(String)? out,
}) {
  final write = out ?? stdout.write;
  return (input ?? stdin)
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
        try {
          write(engine.consoleCommand(line));
        } catch (e) {
          write('console error: $e\n');
        }
      }, onError: (_) {});
}
