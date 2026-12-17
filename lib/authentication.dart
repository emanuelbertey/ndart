/// NIP-42: validación del evento AUTH (kind 22242). Debe estar
/// firmado, traer el `challenge` que mandó el relay en esta
/// conexión, tag `relay` con la URL y `created_at` reciente.
/// Devuelve la pubkey autenticada o null con motivo en [error].
///
/// NIP-42, relay side: validating the AUTH event
/// (kind 22242). The relay sends a random challenge on the
/// connection; the client answers with a signed kind 22242
/// event carrying that exact `challenge` tag, a `relay` tag
/// with the relay URL (ws or wss), and a recent `created_at`
/// (within 10 minutes here). [validateAuth] returns the
/// authenticated pubkey, or null plus a reason in
/// [AuthResult.error].
library;

import 'event.dart';
import 'limites.dart';

/// Outcome of [validateAuth]: exactly one of [pubkey] and
/// [error] is non-null.
class AuthResult {
  /// Successful authentication: [pubkey] is the pubkey that
  /// signed the AUTH event.
  AuthResult.ok(this.pubkey) : error = null;

  /// Failed authentication: [error] explains why, in a form
  /// suitable for the OK message sent back to the client.
  AuthResult.failure(this.error) : pubkey = null;

  /// Authenticated pubkey on success, null on failure.
  final String? pubkey;

  /// Rejection reason on failure, null on success.
  final String? error;
}

/// Todo lo barato del AUTH, sin verificar la firma: kind, formato
/// e id, challenge, relay y vencimiento. Va antes de Schnorr
/// porque un AUTH con challenge ajeno no debe costar la
/// verificación cara en el hilo principal: medido con
/// banco/bench_auth.py, 10 conexiones x 60 AUTH bien firmados con
/// challenge inventado bloquearon el isolate ~1 s y un usuario
/// normal esperó 609-782 ms su EOSE. El handler manda la firma
/// al pool de isolates (como EVENT) solo si esto pasa.
///
/// Every cheap AUTH check, without verifying the signature:
/// kind, event shape and id, challenge, relay tag, size cap
/// and freshness. Returns null when the event passes, or a
/// rejection reason otherwise. This runs before Schnorr
/// verification on purpose: an AUTH with somebody else's
/// challenge must not cost the expensive verification on the
/// main isolate (measured: 10 connections times 60 well
/// signed AUTH events with invented challenges blocked the
/// isolate for about 1 s, and a normal user waited
/// 609-782 ms for their EOSE). The WebSocket handler sends
/// the signature to the isolate pool, like EVENT, only when
/// this passes. [desafio] is the challenge issued on this
/// connection (null when none was issued), and
/// [nowSeconds] overrides the current time, in Unix
/// seconds, mainly for tests.
String? authReasonWithoutSignature(Event e, String? desafio, {int? nowSeconds}) {
  if (desafio == null) {
    return 'auth-required: no hay desafío AUTH en esta conexión';
  }
  if (e.kind != 22242) {
    return 'invalid: AUTH debe ser kind 22242';
  }
  // Tope de tamaño antes de hashear (ver limites.dart,
  // maxTamanoAuth): el AUTH legítimo es chico y uno de 110 KB
  // cobraba el SHA-256 entero en el hilo principal.
  // Size cap before hashing (see limites.dart,
  // maxTamanoAuth): a legitimate AUTH is small, and a
  // 110 KB one used to charge the whole SHA-256 to the
  // main isolate.
  if (authDemasiadoGrande(e.content, e.tags)) {
    return 'invalid: AUTH demasiado grande '
        '(máximo $maxTamanoAuth caracteres entre content y tags)';
  }
  final motivo = e.validateWithoutSignature();
  if (motivo != null) return motivo;
  String? tag(String nombre) {
    for (final t in e.tags) {
      if (t.length >= 2 && t[0] == nombre) return t[1];
    }
    return null;
  }

  if (tag('challenge') != desafio) {
    return 'invalid: challenge no coincide';
  }
  final relay = tag('relay');
  if (relay == null ||
      !(relay.startsWith('ws://') || relay.startsWith('wss://'))) {
    return 'invalid: falta tag relay ws/wss';
  }
  final ahora = nowSeconds ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  if ((ahora - e.createdAt).abs() > 600) {
    return 'invalid: AUTH vencido (10 min)';
  }
  return null;
}

/// Validación completa sincrónica (firma en este isolate), para
/// quien no tiene pool a mano. El handler WS usa
/// [authReasonWithoutSignature] + pool.
///
/// Full synchronous validation, signature included, on this
/// isolate: for callers without an isolate pool at hand.
/// The WebSocket handler instead uses [authReasonWithoutSignature]
/// plus the pool. [desafio] and [nowSeconds] mean the
/// same as in [authReasonWithoutSignature].
AuthResult validateAuth(Event e, String? desafio, {int? nowSeconds}) {
  final motivo = authReasonWithoutSignature(e, desafio, nowSeconds: nowSeconds);
  if (motivo != null) return AuthResult.failure(motivo);
  final motivoFirma = e.validate();
  if (motivoFirma != null) return AuthResult.failure(motivoFirma);
  return AuthResult.ok(e.pubkey);
}
