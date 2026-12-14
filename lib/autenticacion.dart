/// NIP-42: validación del evento AUTH (kind 22242). Debe estar
/// firmado, traer el `challenge` que mandó el relay en esta
/// conexión, tag `relay` con la URL y `created_at` reciente.
/// Devuelve la pubkey autenticada o null con motivo en [error].
library;

import 'evento.dart';
import 'limites.dart';

class ResultadoAuth {
  ResultadoAuth.ok(this.pubkey) : error = null;
  ResultadoAuth.fallo(this.error) : pubkey = null;
  final String? pubkey;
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
String? motivoAuthSinFirma(Evento e, String? desafio, {int? ahoraSegundos}) {
  if (desafio == null) {
    return 'auth-required: no hay desafío AUTH en esta conexión';
  }
  if (e.kind != 22242) {
    return 'invalid: AUTH debe ser kind 22242';
  }
  // Tope de tamaño antes de hashear (ver limites.dart,
  // maxTamanoAuth): el AUTH legítimo es chico y uno de 110 KB
  // cobraba el SHA-256 entero en el hilo principal.
  if (authDemasiadoGrande(e.content, e.tags)) {
    return 'invalid: AUTH demasiado grande '
        '(máximo $maxTamanoAuth caracteres entre content y tags)';
  }
  final motivo = e.validarSinFirma();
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
  final ahora = ahoraSegundos ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  if ((ahora - e.createdAt).abs() > 600) {
    return 'invalid: AUTH vencido (10 min)';
  }
  return null;
}

/// Validación completa sincrónica (firma en este isolate), para
/// quien no tiene pool a mano. El handler WS usa
/// [motivoAuthSinFirma] + pool.
ResultadoAuth validarAuth(Evento e, String? desafio, {int? ahoraSegundos}) {
  final motivo = motivoAuthSinFirma(e, desafio, ahoraSegundos: ahoraSegundos);
  if (motivo != null) return ResultadoAuth.fallo(motivo);
  final motivoFirma = e.validar();
  if (motivoFirma != null) return ResultadoAuth.fallo(motivoFirma);
  return ResultadoAuth.ok(e.pubkey);
}
