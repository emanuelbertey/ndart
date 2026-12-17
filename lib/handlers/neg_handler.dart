/// Handler NIP-77: NEG-OPEN / NEG-MSG / NEG-CLOSE -> NEG-MSG /
/// NEG-ERR. El núcleo binario vive en negentropy.dart; acá solo
/// transporte, filtro, límites y portón 1059 (NIP-17).
///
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
import '../filtro.dart';
import '../remote_signing.dart';
import '../grupos_ocultos.dart';
import '../hex.dart';
import '../limites.dart';
import '../direct_message.dart';
import '../negentropy.dart';
import '../sesion.dart';

/// Registros máximos por reconciliación; más que eso, NEG-ERR
/// blocked con este máximo como 4º elemento (NIP-77).
///
/// Maximum records per reconciliation; above that, a blocked
/// NEG-ERR carries this maximum as its 4th element (NIP-77).
const maxRegistrosNeg = 50000;

void _err(Sesion s, ConexionWs ws, String subId, String motivo, [int? maximo]) {
  s.negentropias[ws]?.remove(subId);
  s.enviar(
      ws, ['NEG-ERR', ecoAcotado(subId), motivo, if (maximo != null) maximo]);
}

// Escaneo manual, sin RegExp creado por llamada: el mensaje
// NEG puede traer ~120.000 caracteres hex (tope de mensaje
// 128 KiB) y el regex costaba 731 µs en el hilo principal con
// hex válido y 1,63 ms con un carácter inválido al final
// (reintentos del `$`), repetible 20 veces/s por conexión;
// el escaneo manual baja a ~132 µs en ambos casos
// (banco/bench_neg_hex.dart, rondas alternadas). Misma
// semántica: largo par, solo 0-9a-f, vacío válido. Se valida
// antes de cargar registros/reconciliar, como antes.
bool _hexValido(String h) => h.length.isEven && esHexMinuscula(h, h.length);

void _responder(
    Sesion s, ConexionWs ws, String subId, Negentropy neg, String mensajeHex) {
  try {
    final r = neg.reconcile(hexABytes(mensajeHex));
    if (r.respuesta != null) {
      s.enviar(ws, ['NEG-MSG', subId, bytesAHex(r.respuesta!)]);
    }
  } on FormatException catch (e) {
    _err(s, ws, subId, 'error: mensaje negentropy inválido (${e.message})');
  }
}

/// Handles a NEG-OPEN message: validates the subscription id,
/// filter and hex payload, applies the private-kind auth gate,
/// loads the matching records within the per-connection budget
/// and answers with the first NEG-MSG (or NEG-ERR).
void alNegOpen(Sesion s, ConexionWs ws, List<dynamic> mensaje) {
  if (mensaje.length < 2 || mensaje[1] is! String) {
    s.enviar(ws, ['NOTICE', 'error: NEG-OPEN sin subscription id']);
    return;
  }
  final subId = mensaje[1] as String;
  if (mensaje.length != 4 ||
      subId.isEmpty ||
      subId.length > 64 ||
      mensaje[2] is! Map ||
      mensaje[3] is! String ||
      !_hexValido(mensaje[3] as String)) {
    _err(s, ws, subId, 'error: NEG-OPEN inválido');
    return;
  }
  final motivo =
      motivoFiltroInvalido(mensaje[2] as Map, s.config.maxValoresFiltro);
  if (motivo != null) {
    _err(s, ws, subId, motivo);
    return;
  }
  final filtro = Filtro((mensaje[2] as Map).cast<String, dynamic>());
  // NIP-04/17/59/78/37/46/47: reconciliar DM legacy kind 4,
  // gift wrap 1059/21059,
  // 78/30078, borradores 31234/1234/10013 o firma remota 24133 o billetera
  // 23194/23195/23196/23197 sin auth revelaría ids ajenos; autenticado, el portón SQL
  // deja solo los propios/destinados (el 24133 efímero nunca
  // se guarda: no reconcilia nada).
  if ((requestsGiftWrap(filtro.kinds) ||
          requestsDataApp(filtro.kinds) ||
          requestsDraft(filtro.kinds) ||
          requestsRemoteSigning(filtro.kinds) ||
          requestsWallet(filtro.kinds) ||
          requestsDirectMessage(filtro.kinds)) &&
      (s.autenticados[ws]?.isEmpty ?? true)) {
    s.emitirDesafio(ws);
    _err(
        s,
        ws,
        subId,
        'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
        'solo para su '
        'destinatario/dueño autenticado');
    return;
  }
  final vivas = s.negentropias.putIfAbsent(ws, () => {});
  if (!vivas.containsKey(subId) && vivas.length >= s.config.maxSuscripciones) {
    _err(s, ws, subId,
        'blocked: ${s.config.maxSuscripciones} reconciliaciones máximo por conexión');
    return;
  }
  // Presupuesto de registros retenidos por conexión entre todas
  // las sesiones (ver limites.dart): reemplazar esta sesión
  // libera los suyos, así que no cuentan contra la nueva. La
  // consulta pide como mucho el presupuesto restante + 1: si el
  // filtro matchea más, se rechaza sin cargar el set entero.
  var retenidos = 0;
  for (final entrada in vivas.entries) {
    if (entrada.key != subId) {
      retenidos += (entrada.value as Negentropy).cantidadRegistros;
    }
  }
  final restante = s.topeRegistrosNeg - retenidos;
  if (restante <= 0) {
    _err(
        s,
        ws,
        subId,
        'blocked: máximo ${s.topeRegistrosNeg} registros '
        'negentropy retenidos por conexión',
        0);
    return;
  }
  final aut = s.autenticados[ws] ?? const <String>{};
  final ocultos = gruposOcultos(s, aut);
  // tope+1: la fila extra prueba que sobra sin cargar todo el set.
  final registros = s.almacen.registros(filtro,
      limite: (restante < maxRegistrosNeg ? restante : maxRegistrosNeg) + 1,
      autenticados: aut,
      ocultarGrupos: ocultos.mensajes,
      ocultarMetadatosGrupos: ocultos.metadatos);
  if (registros.length > maxRegistrosNeg) {
    _err(s, ws, subId, 'blocked: demasiados registros', maxRegistrosNeg);
    return;
  }
  if (registros.length > restante) {
    _err(
        s,
        ws,
        subId,
        'blocked: máximo ${s.topeRegistrosNeg} registros '
        'negentropy retenidos por conexión',
        restante);
    return;
  }
  final neg = Negentropy(
      [for (final (ts, id) in registros) RegistroNegentropy.hex(ts, id)]);
  vivas[subId] = neg; // NEG-OPEN repetido reemplaza la sesión
  _responder(s, ws, subId, neg, mensaje[3] as String);
}

/// Handles a NEG-MSG message on an open reconciliation: feeds
/// the hex payload to the session and replies with the next
/// NEG-MSG, or NEG-ERR if there is no such session.
void alNegMsg(Sesion s, ConexionWs ws, List<dynamic> mensaje) {
  if (mensaje.length < 2 || mensaje[1] is! String) {
    s.enviar(ws, ['NOTICE', 'error: NEG-MSG sin subscription id']);
    return;
  }
  final subId = mensaje[1] as String;
  final neg = s.negentropias[ws]?[subId] as Negentropy?;
  if (neg == null) {
    _err(s, ws, subId, 'closed: no hay reconciliación abierta con ese id');
    return;
  }
  if (mensaje.length != 3 ||
      mensaje[2] is! String ||
      !_hexValido(mensaje[2] as String)) {
    _err(s, ws, subId, 'error: NEG-MSG inválido');
    return;
  }
  _responder(s, ws, subId, neg, mensaje[2] as String);
}

/// Handles a NEG-CLOSE message: drops the reconciliation with
/// that subscription id, if any. No reply is sent.
void alNegClose(Sesion s, ConexionWs ws, List<dynamic> mensaje) {
  if (mensaje.length >= 2 && mensaje[1] is String) {
    s.negentropias[ws]?.remove(mensaje[1]);
  }
}
