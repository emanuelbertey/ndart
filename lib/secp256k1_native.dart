/// BIP-340 Schnorr through libsecp256k1 (the C library from
/// Bitcoin Core), when the prebuilt binary for this platform
/// was downloaded and verified by hook/build.dart (see
/// native_binaries.yaml). Nothing is compiled on the
/// user's machine: the hook fetches a release binary from
/// GitHub, checks its sha256 against the manifest, and only
/// then bundles it as a code asset. When no binary exists
/// for the platform, the download fails, or the hash does
/// not match, this asset is simply absent and every call
/// here returns null, so callers fall back to the pure Dart
/// curve (limbs in AOT, BigInt in JIT) and the relay always
/// starts.
///
/// One context per isolate, created on first use and kept
/// for the isolate's life; the scratch buffers are allocated
/// once and reused, so a verification allocates nothing
/// native. The private key only ever lives in this process's
/// memory, exactly as with the Dart signer: FFI copies it
/// into a native buffer for the call and the buffer is
/// zeroed right after.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

// The code asset hook/build.dart may provide. When it does
// not, calling any of these throws, which _ensureContext
// turns into "unavailable" once and for all.

@Native<Pointer<Void> Function(Uint32)>(symbol: 'secp256k1_context_create')
external Pointer<Void> _contextCreate(int flags);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Pointer<Uint8>)>(
  symbol: 'secp256k1_xonly_pubkey_parse',
)
external int _xonlyPubkeyParse(
  Pointer<Void> ctx,
  Pointer<Uint8> out64,
  Pointer<Uint8> in32,
);

@Native<
  Int32 Function(
    Pointer<Void>,
    Pointer<Uint8>,
    Pointer<Uint8>,
    Size,
    Pointer<Uint8>,
  )
>(symbol: 'secp256k1_schnorrsig_verify')
external int _schnorrsigVerify(
  Pointer<Void> ctx,
  Pointer<Uint8> sig64,
  Pointer<Uint8> msg,
  int msgLength,
  Pointer<Uint8> xonly64,
);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Pointer<Uint8>)>(
  symbol: 'secp256k1_keypair_create',
)
external int _keypairCreate(
  Pointer<Void> ctx,
  Pointer<Uint8> keypair96,
  Pointer<Uint8> seckey32,
);

@Native<
  Int32 Function(
    Pointer<Void>,
    Pointer<Uint8>,
    Pointer<Uint8>,
    Pointer<Uint8>,
    Pointer<Uint8>,
  )
>(symbol: 'secp256k1_schnorrsig_sign32')
external int _schnorrsigSign32(
  Pointer<Void> ctx,
  Pointer<Uint8> sig64,
  Pointer<Uint8> msg32,
  Pointer<Uint8> keypair96,
  Pointer<Uint8> aux32,
);

/// SECP256K1_CONTEXT_NONE: modern libsecp256k1 needs no
/// sign/verify capability flags; the precomputed tables are
/// static in the binary.
const _contextNone = 1;

Pointer<Void>? _ctx;
bool? _available;

// Scratch buffers, allocated once per isolate and reused:
// x-only pubkey (64), keypair (96), signature (64), and one
// 32-byte slot each for pubkey, message, secret and aux.
Pointer<Uint8>? _xonly;
Pointer<Uint8>? _keypair;
Pointer<Uint8>? _sig;
Pointer<Uint8>? _in32a;
Pointer<Uint8>? _in32b;
Pointer<Uint8>? _in32c;

bool _ensureContext() {
  final available = _available;
  if (available != null) return available;
  try {
    final ctx = _contextCreate(_contextNone);
    if (ctx == nullptr) {
      _available = false;
      return false;
    }
    _ctx = ctx;
    _xonly = calloc<Uint8>(64);
    _keypair = calloc<Uint8>(96);
    _sig = calloc<Uint8>(64);
    _in32a = calloc<Uint8>(32);
    _in32b = calloc<Uint8>(32);
    _in32c = calloc<Uint8>(32);
    _available = true;
    return true;
  } catch (_) {
    // No code asset for this platform (or it failed to
    // load): pure Dart from here on, never a crash.
    _available = false;
    return false;
  }
}

/// Whether the libsecp256k1 binary is present and loaded in
/// this isolate. Probing creates the context on first call.
bool get nativeSecp256k1Available => _ensureContext();

void _write(Pointer<Uint8> dst, List<int> bytes) {
  final view = dst.asTypedList(bytes.length);
  view.setAll(0, bytes);
}

/// Verifies a BIP-340 signature with libsecp256k1.
/// Returns true/false for a verdict, or null when the
/// native library is unavailable and the caller must use
/// the Dart curve. Malformed input is a false verdict,
/// never an exception.
bool? nativeVerifySignature(
  List<int> pubkey32,
  List<int> message32,
  List<int> sig64,
) {
  if (pubkey32.length != 32 || message32.length != 32 || sig64.length != 64) {
    return false;
  }
  if (!_ensureContext()) return null;
  try {
    _write(_in32a!, pubkey32);
    if (_xonlyPubkeyParse(_ctx!, _xonly!, _in32a!) != 1) return false;
    _write(_sig!, sig64);
    _write(_in32b!, message32);
    return _schnorrsigVerify(_ctx!, _sig!, _in32b!, 32, _xonly!) == 1;
  } catch (_) {
    _available = false;
    return null;
  }
}

/// Signs a 32-byte message with libsecp256k1, BIP-340
/// default signing with [aux32] as auxiliary randomness.
/// Returns the 64 signature bytes, or null when the native
/// library is unavailable (caller signs in Dart) or the
/// secret is out of range.
Uint8List? nativeSignSignature(
  List<int> privateKey32,
  List<int> message32,
  List<int> aux32,
) {
  if (privateKey32.length != 32 ||
      message32.length != 32 ||
      aux32.length != 32) {
    return null;
  }
  if (!_ensureContext()) return null;
  try {
    _write(_in32a!, privateKey32);
    final created = _keypairCreate(_ctx!, _keypair!, _in32a!);
    // The secret copy does not linger in native memory.
    _in32a!.asTypedList(32).fillRange(0, 32, 0);
    if (created != 1) return null;
    _write(_in32b!, message32);
    _write(_in32c!, aux32);
    final signed = _schnorrsigSign32(_ctx!, _sig!, _in32b!, _keypair!, _in32c!);
    _keypair!.asTypedList(96).fillRange(0, 96, 0);
    if (signed != 1) return null;
    return Uint8List.fromList(_sig!.asTypedList(64));
  } catch (_) {
    _available = false;
    return null;
  }
}
