/// NIP-77 handler: NEG-OPEN / NEG-MSG / NEG-CLOSE to NEG-MSG /
/// NEG-ERR. The binary core lives in negentropy.dart; this file
/// only handles transport, the filter, limits and the kind 1059
/// gate (NIP-17), plus the other private-kind gates below.
library;

import '../conexion_ws.dart';

import '../wallet.dart';
import '../draft.dart';
import '../app_data.dart';
import '../gift_wrap.dart';
import '../filter.dart';
import '../remote_signing.dart';
import '../grupos_ocultos.dart';
import '../hex.dart';
import '../limites.dart';
import '../direct_message.dart';
import '../negentropy.dart';
import '../sesion.dart';

/// Maximum records per reconciliation; above that, a blocked
/// NEG-ERR carries this maximum as its 4th element (NIP-77).
const maxNegRecords = 50000;

void _err(Sesion session, ConexionWs ws, String subId, String reason,
    [int? maximum]) {
  session.negentropias[ws]?.remove(subId);
  session.enviar(
      ws, ['NEG-ERR', ecoAcotado(subId), reason, if (maximum != null) maximum]);
}

// Manual scan, no RegExp created per call: a NEG message can
// carry ~120,000 hex characters (128 KiB message cap) and the
// regex cost 731 µs on the main thread with valid hex and
// 1.63 ms with an invalid character at the end (`$` retries),
// repeatable 20 times/s per connection; the manual scan drops
// to ~132 µs in both cases (banco/bench_neg_hex.dart,
// alternating rounds). Same semantics: even length, only
// 0-9a-f, empty is valid. Validated before loading records or
// reconciling, as before.
bool _isValidHex(String h) => h.length.isEven && isLowercaseHex(h, h.length);

void _respond(Sesion session, ConexionWs ws, String subId, Negentropy neg,
    String hexMessage) {
  try {
    final result = neg.reconcile(hexToBytes(hexMessage));
    if (result.respuesta != null) {
      session.enviar(ws, ['NEG-MSG', subId, bytesToHex(result.respuesta!)]);
    }
  } on FormatException catch (e) {
    _err(session, ws, subId,
        'error: mensaje negentropy inválido (${e.message})');
  }
}

/// Handles a NEG-OPEN message: validates the subscription id,
/// filter and hex payload, applies the private-kind auth gate,
/// loads the matching records within the per-connection budget
/// and answers with the first NEG-MSG (or NEG-ERR).
void handleNegOpen(Sesion session, ConexionWs ws, List<dynamic> message) {
  if (message.length < 2 || message[1] is! String) {
    session.enviar(ws, ['NOTICE', 'error: NEG-OPEN sin subscription id']);
    return;
  }
  final subId = message[1] as String;
  if (message.length != 4 ||
      subId.isEmpty ||
      subId.length > 64 ||
      message[2] is! Map ||
      message[3] is! String ||
      !_isValidHex(message[3] as String)) {
    _err(session, ws, subId, 'error: NEG-OPEN inválido');
    return;
  }
  final reason =
      motivoFiltroInvalido(message[2] as Map, session.config.maxFilterValues);
  if (reason != null) {
    _err(session, ws, subId, reason);
    return;
  }
  final filter = Filter((message[2] as Map).cast<String, dynamic>());
  // NIP-04/17/59/78/37/46/47: reconciling legacy DMs (kind 4),
  // gift wraps (1059/21059), app data (78/30078), drafts
  // (31234/1234/10013), remote signing (24133) or wallet events
  // (23194/23195/23196/23197) without AUTH would reveal other
  // people's ids; once authenticated, the SQL gate keeps only
  // the ones owned by or addressed to that user (the ephemeral
  // 24133 is never stored: it reconciles nothing).
  if ((requestsGiftWrap(filter.kinds) ||
          requestsDataApp(filter.kinds) ||
          requestsDraft(filter.kinds) ||
          requestsRemoteSigning(filter.kinds) ||
          requestsWallet(filter.kinds) ||
          requestsDirectMessage(filter.kinds)) &&
      (session.autenticados[ws]?.isEmpty ?? true)) {
    session.emitirDesafio(ws);
    _err(
        session,
        ws,
        subId,
        'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
        'solo para su '
        'destinatario/dueño autenticado');
    return;
  }
  final live = session.negentropias.putIfAbsent(ws, () => {});
  if (!live.containsKey(subId) &&
      live.length >= session.config.maxSubscriptions) {
    _err(session, ws, subId,
        'blocked: ${session.config.maxSubscriptions} reconciliaciones máximo por conexión');
    return;
  }
  // Budget of records retained per connection across all
  // sessions (see limites.dart): replacing this session frees
  // its records, so they do not count against the new one. The
  // query asks for at most the remaining budget + 1: if the
  // filter matches more, it is rejected without loading the
  // whole set.
  var retained = 0;
  for (final entry in live.entries) {
    if (entry.key != subId) {
      retained += (entry.value as Negentropy).recordCount;
    }
  }
  final remaining = session.topeRegistrosNeg - retained;
  if (remaining <= 0) {
    _err(
        session,
        ws,
        subId,
        'blocked: máximo ${session.topeRegistrosNeg} registros '
        'negentropy retenidos por conexión',
        0);
    return;
  }
  final authenticated = session.autenticados[ws] ?? const <String>{};
  final hidden = gruposOcultos(session, authenticated);
  // cap+1: the extra row proves there is excess without loading the whole set.
  final records = session.almacen.records(filter,
      limite: (remaining < maxNegRecords ? remaining : maxNegRecords) + 1,
      autenticados: authenticated,
      ocultarGrupos: hidden.mensajes,
      ocultarMetadatosGrupos: hidden.metadatos);
  if (records.length > maxNegRecords) {
    _err(session, ws, subId, 'blocked: demasiados registros', maxNegRecords);
    return;
  }
  if (records.length > remaining) {
    _err(
        session,
        ws,
        subId,
        'blocked: máximo ${session.topeRegistrosNeg} registros '
        'negentropy retenidos por conexión',
        remaining);
    return;
  }
  final neg = Negentropy(
      [for (final (ts, id) in records) RegistroNegentropy.hex(ts, id)]);
  live[subId] = neg; // a repeated NEG-OPEN replaces the session
  _respond(session, ws, subId, neg, message[3] as String);
}

/// Handles a NEG-MSG message on an open reconciliation: feeds
/// the hex payload to the session and replies with the next
/// NEG-MSG, or NEG-ERR if there is no such session.
void handleNegMsg(Sesion session, ConexionWs ws, List<dynamic> message) {
  if (message.length < 2 || message[1] is! String) {
    session.enviar(ws, ['NOTICE', 'error: NEG-MSG sin subscription id']);
    return;
  }
  final subId = message[1] as String;
  final neg = session.negentropias[ws]?[subId] as Negentropy?;
  if (neg == null) {
    _err(
        session, ws, subId, 'closed: no hay reconciliación abierta con ese id');
    return;
  }
  if (message.length != 3 ||
      message[2] is! String ||
      !_isValidHex(message[2] as String)) {
    _err(session, ws, subId, 'error: NEG-MSG inválido');
    return;
  }
  _respond(session, ws, subId, neg, message[2] as String);
}

/// Handles a NEG-CLOSE message: drops the reconciliation with
/// that subscription id, if any. No reply is sent.
void handleNegClose(Sesion session, ConexionWs ws, List<dynamic> message) {
  if (message.length >= 2 && message[1] is String) {
    session.negentropias[ws]?.remove(message[1]);
  }
}
