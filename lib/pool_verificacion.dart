/// Pool de isolates que verifica firmas Schnorr en paralelo.
///
/// Verificar una firma cuesta ~2,3 ms de CPU y era el cuello del
/// relay: todo corría en un solo hilo, así que publicar en
/// ráfaga serializaba verificación + SQLite + difusión y la
/// latencia OK crecía con la cola (benchmark_todo: media
/// ~417 ms con 10 usuarios). Acá solo se mueve la firma: el
/// hilo principal sigue atendiendo WebSocket, SQLite y difusión,
/// y el handler procesa cada evento verificado en orden de
/// llegada (ver Sesion.encadenarEvento), así duplicados,
/// reemplazables y borrados no cambian de semántica.
///
/// Backpressure: cola acotada (maxColaVerificacion); llena, el
/// trabajo ni se acepta y el handler rechaza con rate-limited.
/// Fallback: si un isolate muere o el pool no puede arrancar,
/// ese trabajo se verifica en el hilo principal como antes;
/// el relay nunca deja de verificar por culpa del pool.
/// trabajadores = 0 desactiva el pool (verificación sincrónica
/// en el hilo principal, el comportamiento histórico).
///
/// English: a pool of isolates that verifies Schnorr
/// signatures in parallel. Verifying one signature costs
/// about 2.3 ms of CPU and was the relay bottleneck: with a
/// single thread, publishing in bursts serialized
/// verification, SQLite and broadcast. Only the signature
/// check moves to the pool; the main isolate keeps handling
/// WebSocket, SQLite and broadcast, and the handler still
/// processes each verified event in arrival order, so
/// duplicates, replaceables and deletions keep their
/// semantics. The queue is bounded: when full, work is not
/// accepted and the handler rejects with rate-limited. If an
/// isolate dies or the pool cannot start, that job is
/// verified on the main isolate instead, so the relay never
/// stops verifying because of the pool. A worker count of 0
/// disables the pool (synchronous verification on the main
/// isolate, the historical behavior).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'hex.dart';
import 'limites.dart';
import 'verify.dart';

/// Outcome of a signature check: [ResultadoFirma.valida] when
/// the Schnorr signature matches, [ResultadoFirma.invalida]
/// otherwise.
enum ResultadoFirma { valida, invalida }

class _Trabajo {
  _Trabajo(this.id, this.pubkey, this.idEvento, this.sig);
  final int id;
  final String pubkey;
  final String idEvento;
  final String sig;
  final completer = Completer<ResultadoFirma>();
}

class _Trabajador {
  Isolate? isolate;
  SendPort? puerto;
  _Trabajo? actual;
  final respuestas = ReceivePort();
  final errores = ReceivePort();
  final salida = ReceivePort();
  bool get libre => puerto != null && actual == null;
}

/// Parallel Schnorr verification pool; see the library doc
/// above for the backpressure and fallback rules.
class PoolVerificacion {
  /// Creates a pool. [trabajadores] defaults to
  /// [trabajadoresPorDefecto]; pass 0 to disable the pool.
  /// [colaMax] bounds how many jobs may wait for a free
  /// isolate before new work is refused.
  PoolVerificacion({int? trabajadores, this.colaMax = maxColaVerificacion})
      : trabajadores = trabajadores ?? trabajadoresPorDefecto();

  /// Isolates de verificación. 0 = desactivado.
  ///
  /// Verification isolates. 0 means disabled.
  final int trabajadores;

  /// Trabajos esperando un isolate libre, como máximo.
  ///
  /// Maximum jobs waiting for a free isolate.
  final int colaMax;

  /// Por defecto un isolate por núcleo menos el hilo principal.
  ///
  /// Default worker count: one isolate per core minus the
  /// main isolate, clamped between 1 and 8.
  static int trabajadoresPorDefecto() {
    final n = Platform.numberOfProcessors - 1;
    return n < 1 ? 1 : (n > 8 ? 8 : n);
  }

  final _cola = Queue<_Trabajo>();
  final _trabajadores = <_Trabajador>[];
  var _secuencia = 0;
  var _enVuelo = 0;
  var _arrancado = false;
  var _roto = false;
  var _cerrado = false;
  var _reemplazos = 0;

  /// Trabajos aceptados sin completar (en cola + verificando).
  ///
  /// Accepted jobs not yet completed (queued plus running).
  int get enVuelo => _enVuelo;

  /// Isolates vivos con puerto listo (para tests/diagnóstico).
  ///
  /// Live isolates whose port is ready (for tests/diagnostics).
  int get listos => _trabajadores.where((t) => t.puerto != null).length;

  /// Whether the pool will take work: workers enabled, not
  /// broken and not closed.
  bool get activo => trabajadores > 0 && !_roto && !_cerrado;

  /// Encola la verificación de una firma. Devuelve null si la
  /// cola está llena (backpressure: rechazar sin verificar).
  /// Con el pool desactivado/roto/cerrado verifica local y
  /// devuelve el resultado ya resuelto.
  ///
  /// Queues verification of one signature, given the author
  /// [pubkey], the event id [idEvento] and the signature
  /// [sig], all hex. Returns null when the queue is full
  /// (backpressure: reject without verifying). With the pool
  /// disabled, broken or closed it verifies locally and
  /// returns an already-resolved future.
  Future<ResultadoFirma>? verificar(
      String pubkey, String idEvento, String sig) {
    if (!activo) {
      return Future.value(_local(pubkey, idEvento, sig));
    }
    if (_enVuelo >= trabajadores + colaMax) return null;
    _enVuelo++;
    final trabajo = _Trabajo(++_secuencia, pubkey, idEvento, sig);
    _cola.add(trabajo);
    _arrancarPerezoso();
    _despachar();
    return trabajo.completer.future;
  }

  ResultadoFirma _local(String pubkey, String idEvento, String sig) =>
      verifySignature(pubkey, hexToBytes(idEvento), sig)
          ? ResultadoFirma.valida
          : ResultadoFirma.invalida;

  /// Levanta los isolates y espera a que estén listos (con la
  /// verificación ya calentada, ver _verificador). Lo llama el
  /// relay al escuchar: el costo de arrancar isolates y del
  /// JIT se paga una vez al inicio, no con los primeros
  /// eventos. Si algo falla, el pool queda roto y verificar
  /// cae a local; arrancar nunca tira.
  ///
  /// Starts the isolates and waits until they are ready, with
  /// verification already warmed up. The relay calls this
  /// when it starts listening, so isolate startup and JIT
  /// cost are paid once up front instead of on the first
  /// events. On failure the pool stays broken and [verificar]
  /// falls back to local checks; this never throws.
  Future<void> arrancar() async {
    if (!activo || _arrancado) return;
    _arrancado = true;
    for (var i = 0; i < trabajadores; i++) {
      _crearTrabajador();
    }
    final fin = DateTime.now().add(const Duration(seconds: 15));
    while (!_roto && listos < trabajadores && DateTime.now().isBefore(fin)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  void _arrancarPerezoso() {
    if (_arrancado) return;
    _arrancado = true;
    for (var i = 0; i < trabajadores; i++) {
      _crearTrabajador();
    }
  }

  void _crearTrabajador() {
    final t = _Trabajador();
    _trabajadores.add(t);
    t.respuestas.listen((mensaje) {
      if (mensaje is SendPort) {
        t.puerto = mensaje;
        _despachar();
        return;
      }
      final m = mensaje as List;
      final trabajo = t.actual;
      t.actual = null;
      if (trabajo != null && trabajo.id == m[0]) {
        _completar(trabajo,
            (m[1] as bool) ? ResultadoFirma.valida : ResultadoFirma.invalida);
      }
      _despachar();
    });
    t.errores.listen((_) => _trabajadorMuerto(t));
    t.salida.listen((_) => _trabajadorMuerto(t));
    _spawn(t);
  }

  Future<void> _spawn(_Trabajador t) async {
    try {
      t.isolate = await Isolate.spawn(_verificador, t.respuestas.sendPort,
          onError: t.errores.sendPort, onExit: t.salida.sendPort);
      if (_cerrado) t.isolate?.kill(priority: Isolate.immediate);
    } catch (_) {
      // Sin isolates (p. ej. plataforma restringida): fallback
      // local para todo, como antes del pool.
      _roto = true;
      _trabajadorMuerto(t, reemplazar: false);
      _vaciarLocal();
    }
  }

  /// Un isolate murió (error o salida inesperada): su trabajo
  /// en curso se verifica local y se levanta un reemplazo,
  /// con tope para no entrar en bucle si algo anda mal.
  void _trabajadorMuerto(_Trabajador t, {bool reemplazar = true}) {
    if (!_trabajadores.remove(t)) return;
    t.respuestas.close();
    t.errores.close();
    t.salida.close();
    final trabajo = t.actual;
    t.actual = null;
    if (trabajo != null) {
      _completar(
          trabajo, _local(trabajo.pubkey, trabajo.idEvento, trabajo.sig));
    }
    if (_cerrado || !reemplazar) return;
    if (++_reemplazos > trabajadores * 4) {
      _roto = true;
      _vaciarLocal();
      return;
    }
    _crearTrabajador();
  }

  void _despachar() {
    for (final t in _trabajadores) {
      if (_cola.isEmpty) return;
      if (!t.libre) continue;
      final trabajo = _cola.removeFirst();
      t.actual = trabajo;
      t.puerto!
          .send([trabajo.id, trabajo.pubkey, trabajo.idEvento, trabajo.sig]);
    }
  }

  void _completar(_Trabajo trabajo, ResultadoFirma resultado) {
    _enVuelo--;
    if (!trabajo.completer.isCompleted) {
      trabajo.completer.complete(resultado);
    }
  }

  /// Pool roto: todo lo encolado se verifica en este hilo.
  void _vaciarLocal() {
    while (_cola.isNotEmpty) {
      final trabajo = _cola.removeFirst();
      _completar(
          trabajo, _local(trabajo.pubkey, trabajo.idEvento, trabajo.sig));
    }
  }

  /// Apagado limpio: no acepta trabajos nuevos (verificar pasa
  /// a local), espera a que los en vuelo terminen y mata los
  /// isolates. Si algo se cuelga, a los 5 s mata igual y lo
  /// pendiente se completa verificando local.
  ///
  /// Clean shutdown: stops accepting new jobs ([verificar]
  /// goes local), waits for in-flight jobs to finish and
  /// kills the isolates. If something hangs, after 5 seconds
  /// it kills them anyway and completes whatever is pending
  /// by verifying locally.
  Future<void> close() async {
    if (_cerrado) return;
    _cerrado = true;
    final fin = DateTime.now().add(const Duration(seconds: 5));
    while (_enVuelo > 0 && DateTime.now().isBefore(fin)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final t in _trabajadores.toList()) {
      t.isolate?.kill(priority: Isolate.immediate);
      _trabajadorMuerto(t, reemplazar: false);
    }
    _vaciarLocal();
  }
}

/// Entrada del isolate verificador: calienta la verificación
/// con un vector público conocido (el evento de ejemplo de
/// rust-nostr del test de interoperabilidad) para que el JIT
/// compile curva/Schnorr antes del primer evento real — sin
/// esto, cada isolate pagaba su compilación durante la
/// primera ráfaga y el pool rendía peor que un solo hilo en
/// el banco —, anuncia su puerto y responde
/// [idTrabajo, firmaVálida] por cada pedido.
void _verificador(SendPort principal) {
  const pubkeyCalentamiento =
      'f86c44a2de95d9149b51c6a29afeabba264c18e2fa7c49de93424a0c56947785';
  const idCalentamiento =
      '2be17aa3031bdcb006f0fce80c146dea9c1c0268b0af2398bb673365c6444d45';
  const sigCalentamiento =
      'a5d9290ef9659083c490b303eb7ee41356d8778ff19f2f91776c8dc4443388a64'
      'ffcf336e61af4c25c05ac3ae952d1ced889ed655b67790891222aaa15b99fdd';
  for (var i = 0; i < 30; i++) {
    verifySignature(
        pubkeyCalentamiento, hexToBytes(idCalentamiento), sigCalentamiento);
  }
  final puerto = ReceivePort();
  principal.send(puerto.sendPort);
  puerto.listen((mensaje) {
    final m = mensaje as List;
    final ok = verifySignature(
        m[1] as String, hexToBytes(m[2] as String), m[3] as String);
    principal.send([m[0], ok]);
  });
}
