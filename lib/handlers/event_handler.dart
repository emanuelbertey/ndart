/// Handler for the EVENT message: validates, stores and
/// broadcasts. The shape-validator chain lives in
/// validadores_contenido/sociales/multimedia/lists.dart (in
/// that order, with the NIP-29 group module in the middle, as
/// always), the entry gates in event_gates.dart and the
/// live broadcast in event_broadcast.dart. What stays here is
/// the flow: parsing, signature (isolate pool), gates, chain,
/// special kinds (5/62/43), storing and broadcasting.
library;

import 'dart:convert';
import '../conexion_ws.dart';

import '../access.dart';
import '../event.dart';
import '../expiration.dart';
import '../cache_grupos.dart';
import '../moderacion_grupo.dart';
import '../validacion_grupo.dart';
import '../hex.dart';
import '../limites.dart';
import '../pool_verificacion.dart';
import '../sesion.dart';
import '../vanish.dart';
import '../verificar.dart';
import 'event_broadcast.dart';
import 'firmas_secundarias.dart';
import 'event_gates.dart';
import 'validadores_contenido.dart';
import 'validadores_listas.dart';
import 'validadores_multimedia.dart';
import 'validadores_sociales.dart';

/// Handles an incoming EVENT message on [ws]: parses the event,
/// applies the cheap caps (tags, future created_at), the
/// exact-duplicate shortcut, format/id validation and the
/// Schnorr signature (isolate pool, or synchronous when the
/// pool is disabled), and queues the rest in arrival order to
/// store and broadcast. Replies OK true/false per NIP-01 (or
/// NOTICE when there is not even an id), and rate-limited when
/// the verification queue or the event chain is full.
void alEvento(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  final evento = mensaje.length >= 2 ? Event.fromJson(mensaje[1]) : null;
  if (evento == null) {
    // NIP-01: OK is a MUST in reply to EVENT; with an id the
    // reply is OK false, without one only NOTICE is possible.
    final crudo = mensaje.length >= 2 ? mensaje[1] : null;
    final id = crudo is Map ? crudo['id'] : null;
    if (id is String) {
      sesion.enviar(
          ws, ['OK', ecoAcotado(id), false, 'invalid: evento mal formado']);
    } else {
      sesion.enviar(ws, ['NOTICE', 'error: evento mal formado']);
    }
    return;
  }
  // Tag cap before verifying the signature (expensive work).
  if (evento.tags.length > sesion.config.maxTags) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'invalid: ${evento.tags.length} tags, máximo ${sesion.config.maxTags}'
    ]);
    return;
  }
  // Future cap before hashing/verifying (see limites.dart,
  // maxAdelantoCreatedAtSegundos): a created_at from year 9999
  // pinned the event on top of every REQ and poisoned its
  // author's replaceable event.
  if (evento.createdAt >
      DateTime.now().millisecondsSinceEpoch ~/ 1000 +
          maxAdelantoCreatedAtSegundos) {
    sesion.enviar(ws, [
      'OK',
      ecoAcotado(evento.id),
      false,
      'invalid: created_at demasiado en el futuro '
          '(máximo $maxAdelantoCreatedAtSegundos s de adelanto)'
    ]);
    return;
  }
  // Exact duplicate already stored (field by field against the
  // row, AlmacenSqlite.esDuplicadoExacto): it already passed
  // hash, signature and shape validators when it came in, so
  // all three are skipped — re-verifying Schnorr saturated the
  // pool (banco/bench_duplicado.py) and re-hashing plus
  // re-validating the shape on the main thread cost ~3.3 ms
  // per large duplicate, with the honest OK at 15-19 s in the
  // middle of a flood (banco/bench_duplicado_cadena.py). It
  // still enters the chain in arrival order and _procesar
  // applies the state/time rules (bans, expiration, protected,
  // deletion, groups) as with any other event. A stored id
  // with any differing field does not take the shortcut: it
  // goes on below, where the hash does not match.
  if (sesion.almacen.esDuplicadoExacto(evento)) {
    if (sesion.poolVerificacion.trabajadores == 0) {
      _procesar(sesion, ws, evento, duplicadoExacto: true);
    } else if (!sesion.encadenarEvento(
        () async => _procesar(sesion, ws, evento, duplicadoExacto: true),
        esDuplicado: true)) {
      // Chain full (see limites.dart, maxCadenaEventos): the
      // duplicate is already stored, retrying later answers
      // `duplicate`; queueing it without a cap let a duplicate
      // flood pile up work and memory.
      sesion.enviar(ws, [
        'OK',
        evento.id,
        false,
        'rate-limited: cadena de eventos llena, reintentá'
      ]);
    }
    return;
  }
  // Format and id on this thread; the Schnorr signature, the
  // expensive part, goes to the isolate pool. The per-connection
  // rate limit was already applied before parsing (relay.dart),
  // so flooding does not fill the verification queue for free.
  final motivo = evento.validateWithoutSignature();
  if (motivo != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivo]);
    return;
  }
  // The outer signature also goes through the id+sig cache in
  // event.dart (the id is already the hash of the fields, so
  // the same id+sig is the same verification): before, only
  // embedded signatures seeded it, and repeating the same
  // event with an invalid signature — or the same valid
  // ephemeral, which is not stored and misses the duplicate
  // shortcut — paid one Schnorr check in the pool per
  // repetition, just like varying the garbage, filling the
  // queue until honest clients were rate-limited
  // (banco/bench_firma_repetida.py: 846 EVENT/s for the same
  // invalid signature against 919/s varying it, and 531 of
  // 800 repeated ephemerals rejected for a full queue).
  final firmaCache = Event.signatureInCache(evento.id, evento.sig);
  if (firmaCache == false) {
    sesion.enviar(
        ws, ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
    return;
  }
  if (sesion.poolVerificacion.trabajadores == 0) {
    // Pool disabled: synchronous verification, as before,
    // unless the cache already holds it.
    if (firmaCache == null) {
      if (!verificarFirma(evento.pubkey, hexABytes(evento.id), evento.sig)) {
        Event.storeSignatureInCache(evento.id, evento.sig, false);
        sesion.enviar(ws,
            ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
        return;
      }
      Event.storeSignatureInCache(evento.id, evento.sig, true);
    }
    _procesar(sesion, ws, evento);
    return;
  }
  final Future<ResultadoFirma>? firma;
  if (firmaCache == true) {
    firma = Future.value(ResultadoFirma.valida);
  } else {
    firma = sesion.poolVerificacion
        .verificar(evento.pubkey, evento.id, evento.sig)
        ?.then((resultado) {
      Event.storeSignatureInCache(
          evento.id, evento.sig, resultado == ResultadoFirma.valida);
      return resultado;
    });
  }
  if (firma == null) {
    // Backpressure: verification queue full, rejected without
    // verifying or storing (see limites.dart).
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'rate-limited: cola de verificación llena, reintentá'
    ]);
    return;
  }
  // Secondary signatures (delegation token, embedded
  // event) also go to the pool, in parallel with the outer
  // one: the validators verified them synchronously on the
  // main thread and varying the garbage in every EVENT
  // forced one Schnorr check per event there (see
  // firmas_secundarias.dart). A full queue means the same
  // backpressure as the outer signature, without storing.
  final secundarias = enviarFirmasSecundarias(sesion.poolVerificacion, evento);
  if (secundarias == null) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'rate-limited: cola de verificación llena, reintentá'
    ]);
    return;
  }
  // The signature is verified now, in parallel; the rest
  // (store, broadcast, OK) runs in arrival order through the
  // session chain, so duplicate, replaceable and deletion
  // semantics do not change.
  final entro = sesion.encadenarEvento(() async {
    if (await firma == ResultadoFirma.invalida) {
      sesion.enviar(
          ws, ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
      return;
    }
    // Await the secondary ones in here: they seed their
    // cache and the validator finds them without
    // re-verifying synchronously. The chain waits, the
    // main thread does not.
    await Future.wait(secundarias);
    _procesar(sesion, ws, evento);
  });
  if (!entro) {
    // Only if the configured verification queue exceeds the
    // chain cap (see limites.dart): same backpressure as the
    // pool queue, without storing.
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'rate-limited: cadena de eventos llena, reintentá'
    ]);
  }
}

/// Already-verified event: per-NIP rules, store and broadcast.
/// Runs on the main thread and in arrival order. With
/// [duplicadoExacto] the shape validators are skipped (pure
/// functions of the event, already passed when it was stored);
/// the state/time gates and the group module still run.
void _procesar(Sesion sesion, ConexionWs ws, Event evento,
    {bool duplicadoExacto = false}) {
  if (!passesEventGates(sesion, ws, evento)) return;
  final g = sesion.gestion;
  if (!duplicadoExacto) {
    final motivoCadena = motivoContenidoInvalido(evento);
    if (motivoCadena != null) {
      sesion.enviar(ws, ['OK', evento.id, false, motivoCadena]);
      return;
    }
  }
  // NIP-29: moderation/join/leave are consumed by the group
  // module; a normal event with a managed-group h tag is
  // validated (member if restricted, supported_kinds, previous,
  // late) and 39000-39005 metadata is signed only by the relay.
  if (manejarEventoGrupo(sesion, ws, evento)) return;
  final motivoGrupo = motivoEventoGrupo(sesion, evento);
  if (motivoGrupo != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivoGrupo]);
    return;
  }
  if (!duplicadoExacto) {
    final motivoResto = motivoSocialInvalido(evento) ??
        motivoMultimediaInvalido(evento) ??
        motivoListasInvalido(evento);
    if (motivoResto != null) {
      sesion.enviar(ws, ['OK', evento.id, false, motivoResto]);
      return;
    }
  }
  // NIP-40: expired (or malformed tag) neither enters nor is
  // broadcast.
  final expiracion = Expiration.fromEvent(evento);
  if (expiracion.error != null) {
    sesion.enviar(ws, ['OK', evento.id, false, expiracion.error]);
    return;
  }
  if (expiracion.expired) {
    sesion.enviar(
        ws, ['OK', evento.id, false, 'invalid: evento expirado (NIP-40)']);
    return;
  }
  // NIP-09: what its author deleted does not come back in.
  if (sesion.almacen.estaBorrado(evento)) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'blocked: evento borrado por su autor (NIP-09)'
    ]);
    return;
  }
  // NIP-09: kind 5 deletes what it references before being
  // stored and broadcast, so subscribers learn of the deletion.
  if (evento.kind == 5) {
    invalidarCacheGrupo(sesion);
    final motivoBorrado = sesion.almacen.aplicarBorrado(evento);
    if (motivoBorrado != null) {
      sesion.enviar(ws, ['OK', evento.id, false, motivoBorrado]);
      return;
    }
  }
  // NIP-62: a vanish that applies here deletes everything and
  // leaves a tombstone; the request is stored only in the
  // vanish table, not as an event.
  if (evento.kind == 62) {
    if (relaysVanish(evento).isEmpty) {
      sesion.enviar(ws,
          ['OK', evento.id, false, 'invalid: vanish sin tag relay (NIP-62)']);
      return;
    }
    if (vanishApplies(evento, sesion.urlPublica)) {
      invalidarCacheGrupo(sesion);
      sesion.almacen.aplicarVanish(evento.pubkey, evento.createdAt);
      g.registrarVanish(
          evento.pubkey, evento.createdAt, jsonEncode(evento.toJson()));
      sesion.enviar(ws, ['OK', evento.id, true, '']);
      broadcastEvent(sesion, evento);
      return;
    }
  }
  // NIP-43: ephemeral join/leave with the - tag (NIP-70 auth
  // was already required).
  if (evento.kind == 28934 || evento.kind == 28936) {
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if ((ahora - evento.createdAt).abs() > 600) {
      sesion.enviar(ws, [
        'OK',
        evento.id,
        false,
        'invalid: created_at fuera de ventana (NIP-43)'
      ]);
      return;
    }
    if (evento.kind == 28936) {
      final era = g.esMiembro(evento.pubkey);
      g.quitarMiembro(evento.pubkey);
      if (era) publishLeave(sesion, evento.pubkey);
      sesion.enviar(ws, ['OK', evento.id, true, 'info: acceso revocado']);
      return;
    }
    if (g.esMiembro(evento.pubkey)) {
      sesion.enviar(ws, ['OK', evento.id, true, 'duplicate: ya sos miembro']);
      return;
    }
    final claim = evento.tags
        .where((t) => t.length >= 2 && t[0] == 'claim')
        .map((t) => t[1])
        .firstOrNull;
    if (claim == null || !g.claimValido(claim)) {
      sesion.enviar(
          ws, ['OK', evento.id, false, 'restricted: invite code inválido']);
      return;
    }
    g.borrarClaim(claim);
    g.agregarMiembro(evento.pubkey);
    publishJoin(sesion, evento.pubkey);
    sesion.enviar(ws, ['OK', evento.id, true, 'info: bienvenido']);
    return;
  }
  // Ephemeral (20000-29999): broadcast but not stored.
  final nuevo = evento.isEphemeral || sesion.almacen.guardar(evento);
  if (nuevo && evento.kind >= 39000 && evento.kind <= 39005) {
    invalidarCacheGrupo(sesion, evento.dIdentifier);
  }
  sesion
      .enviar(ws, ['OK', evento.id, true, nuevo ? '' : 'duplicate: ya estaba']);
  if (!nuevo) return;
  broadcastEvent(sesion, evento);
}
