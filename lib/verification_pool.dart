/// A pool of isolates that verifies Schnorr signatures in
/// parallel. Verifying one signature costs about 2.3 ms of
/// CPU and was the relay bottleneck: with a single thread,
/// publishing in bursts serialized verification, SQLite and
/// broadcast. Only the signature check moves to the pool;
/// the main isolate keeps handling WebSocket, SQLite and
/// broadcast, and the handler still processes each verified
/// event in arrival order, so duplicates, replaceables and
/// deletions keep their semantics. The queue is bounded:
/// when full, work is not accepted and the handler rejects
/// with rate-limited. If an isolate dies or the pool cannot
/// start, that job is verified on the main isolate instead,
/// so the relay never stops verifying because of the pool.
/// A worker count of 0 disables the pool (synchronous
/// verification on the main isolate, the historical
/// behavior).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'hex.dart';
import 'limits.dart';
import 'verify.dart';

/// Outcome of a signature check: [SignatureResult.valid]
/// when the Schnorr signature matches,
/// [SignatureResult.invalid] otherwise.
enum SignatureResult { valid, invalid }

class _Job {
  _Job(this.id, this.pubkey, this.eventId, this.sig);
  final int id;
  final String pubkey;
  final String eventId;
  final String sig;
  final completer = Completer<SignatureResult>();
}

class _Worker {
  Isolate? isolate;
  SendPort? port;
  _Job? current;
  final responses = ReceivePort();
  final errors = ReceivePort();
  final exit = ReceivePort();
  bool get isFree => port != null && current == null;
}

/// Parallel Schnorr verification pool; see the library doc
/// above for the backpressure and fallback rules.
class VerificationPool {
  /// Creates a pool. [workers] defaults to [defaultWorkers];
  /// pass 0 to disable the pool. [queueCap] bounds how many
  /// jobs may wait for a free isolate before new work is
  /// refused.
  VerificationPool({int? workers, this.queueCap = maxVerificationQueue})
    : workers = workers ?? defaultWorkers();

  /// Verification isolates. 0 means disabled.
  int workers;

  /// Maximum jobs waiting for a free isolate.
  final int queueCap;

  /// Default worker count: one isolate per core minus the
  /// main isolate, clamped between 1 and 8.
  static int defaultWorkers() {
    final n = Platform.numberOfProcessors - 1;
    return n < 1 ? 1 : (n > 8 ? 8 : n);
  }

  final _queue = Queue<_Job>();
  final _workers = <_Worker>[];
  var _sequence = 0;
  var _inFlight = 0;
  var _started = false;
  var _broken = false;
  var _closed = false;
  var _replacements = 0;

  /// Accepted jobs not yet completed (queued plus running).
  int get inFlight => _inFlight;

  /// Caps the pool before it starts (relay.dart: with
  /// WS workers active each worker verifies the outer
  /// signature of its own EVENTs, so the main pool only
  /// serves the main isolate's clients and secondary
  /// signatures; a full pool on top would oversubscribe
  /// the cores). No-op once started.
  void capBeforeStart(int max) {
    if (!_started && workers > max) workers = max;
  }

  /// Live isolates whose port is ready (for tests/diagnostics).
  int get ready => _workers.where((t) => t.port != null).length;

  /// Whether the pool will take work: workers enabled, not
  /// broken and not closed.
  bool get active => workers > 0 && !_broken && !_closed;

  /// Queues verification of one signature, given the author
  /// [pubkey], the event id [eventId] and the signature
  /// [sig], all hex. Returns null when the queue is full
  /// (backpressure: reject without verifying). With the pool
  /// disabled, broken or closed it verifies locally and
  /// returns an already-resolved future.
  Future<SignatureResult>? verify(String pubkey, String eventId, String sig) {
    if (!active) {
      return Future.value(_local(pubkey, eventId, sig));
    }
    if (_inFlight >= workers + queueCap) return null;
    _inFlight++;
    final job = _Job(++_sequence, pubkey, eventId, sig);
    _queue.add(job);
    _startLazily();
    _dispatch();
    return job.completer.future;
  }

  SignatureResult _local(String pubkey, String eventId, String sig) =>
      verifySignature(pubkey, hexToBytes(eventId), sig)
      ? SignatureResult.valid
      : SignatureResult.invalid;

  /// Starts the isolates and waits until they are ready, with
  /// verification already warmed up. The relay calls this
  /// when it starts listening, so isolate startup and JIT
  /// cost are paid once up front instead of on the first
  /// events. On failure the pool stays broken and [verify]
  /// falls back to local checks; this never throws.
  Future<void> start() async {
    if (!active || _started) return;
    _started = true;
    for (var i = 0; i < workers; i++) {
      _createWorker();
    }
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (!_broken && ready < workers && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  void _startLazily() {
    if (_started) return;
    _started = true;
    for (var i = 0; i < workers; i++) {
      _createWorker();
    }
  }

  void _createWorker() {
    final t = _Worker();
    _workers.add(t);
    t.responses.listen((message) {
      if (message is SendPort) {
        t.port = message;
        _dispatch();
        return;
      }
      final m = message as List;
      final job = t.current;
      t.current = null;
      if (job != null && job.id == m[0]) {
        _complete(
          job,
          (m[1] as bool) ? SignatureResult.valid : SignatureResult.invalid,
        );
      }
      _dispatch();
    });
    t.errors.listen((_) => _workerDied(t));
    t.exit.listen((_) => _workerDied(t));
    _spawn(t);
  }

  Future<void> _spawn(_Worker t) async {
    try {
      t.isolate = await Isolate.spawn(
        _verifier,
        t.responses.sendPort,
        onError: t.errors.sendPort,
        onExit: t.exit.sendPort,
      );
      if (_closed) t.isolate?.kill(priority: Isolate.immediate);
    } catch (_) {
      // No isolates (e.g. a restricted platform): local
      // fallback for everything, as before the pool.
      _broken = true;
      _workerDied(t, replace: false);
      _drainLocally();
    }
  }

  /// An isolate died (error or unexpected exit): its current
  /// job is verified locally and a replacement is started,
  /// capped so a persistent failure cannot loop forever.
  void _workerDied(_Worker t, {bool replace = true}) {
    if (!_workers.remove(t)) return;
    t.responses.close();
    t.errors.close();
    t.exit.close();
    final job = t.current;
    t.current = null;
    if (job != null) {
      _complete(job, _local(job.pubkey, job.eventId, job.sig));
    }
    if (_closed || !replace) return;
    if (++_replacements > workers * 4) {
      _broken = true;
      _drainLocally();
      return;
    }
    _createWorker();
  }

  void _dispatch() {
    for (final t in _workers) {
      if (_queue.isEmpty) return;
      if (!t.isFree) continue;
      final job = _queue.removeFirst();
      t.current = job;
      t.port!.send([job.id, job.pubkey, job.eventId, job.sig]);
    }
  }

  void _complete(_Job job, SignatureResult result) {
    _inFlight--;
    if (!job.completer.isCompleted) {
      job.completer.complete(result);
    }
  }

  /// Broken pool: everything queued is verified on this
  /// isolate.
  void _drainLocally() {
    while (_queue.isNotEmpty) {
      final job = _queue.removeFirst();
      _complete(job, _local(job.pubkey, job.eventId, job.sig));
    }
  }

  /// Clean shutdown: stops accepting new jobs ([verify] goes
  /// local), waits for in-flight jobs to finish and kills
  /// the isolates. If something hangs, after 5 seconds it
  /// kills them anyway and completes whatever is pending by
  /// verifying locally.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (_inFlight > 0 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final t in _workers.toList()) {
      t.isolate?.kill(priority: Isolate.immediate);
      _workerDied(t, replace: false);
    }
    _drainLocally();
  }
}

/// Verifier isolate entry point: warms verification up with
/// a known public vector (the rust-nostr example event from
/// the interoperability test) so the JIT compiles the
/// curve/Schnorr code before the first real event — without
/// this, each isolate paid its compilation during the first
/// burst and the pool performed worse than a single thread
/// on the bench — then announces its port and replies
/// [jobId, signatureValid] to each request.
void _verifier(SendPort mainPort) {
  const warmupPubkey =
      'f86c44a2de95d9149b51c6a29afeabba264c18e2fa7c49de93424a0c56947785';
  const warmupId =
      '2be17aa3031bdcb006f0fce80c146dea9c1c0268b0af2398bb673365c6444d45';
  const warmupSig =
      'a5d9290ef9659083c490b303eb7ee41356d8778ff19f2f91776c8dc4443388a64'
      'ffcf336e61af4c25c05ac3ae952d1ced889ed655b67790891222aaa15b99fdd';
  for (var i = 0; i < 30; i++) {
    verifySignature(warmupPubkey, hexToBytes(warmupId), warmupSig);
  }
  final port = ReceivePort();
  mainPort.send(port.sendPort);
  port.listen((message) {
    final m = message as List;
    final ok = verifySignature(
      m[1] as String,
      hexToBytes(m[2] as String),
      m[3] as String,
    );
    mainPort.send([m[0], ok]);
  });
}
