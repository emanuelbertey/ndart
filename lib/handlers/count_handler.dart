/// Handler del mensaje COUNT (NIP-45): cuenta eventos que matchean
/// los filtros (OR entre filtros, sin duplicar) y responde una
/// sola vez. No es suscripción: no guarda estado ni difunde en
/// vivo, así que no consume cupo de suscripciones. El conteo es
/// exacto en SQLite (`approximate: false`); el HyperLogLog
/// opcional de la NIP no se emite. Si se rechaza, va `CLOSED`
/// como manda la NIP-45.
///
/// Handler for the COUNT message (NIP-45): counts the events that
/// match the filters (OR across filters, without duplicates) and
/// replies only once. It is not a subscription: it keeps no state
/// and streams nothing live, so it consumes no subscription quota.
/// The count is exact in SQLite (`approximate: false`); the
/// optional HyperLogLog from the NIP is not emitted. When it is
/// rejected, the reply is `CLOSED`, as NIP-45 requires.
library;

import '../conexion_ws.dart';

import '../wallet.dart';
import '../draft.dart';
import '../app_data.dart';
import '../gift_wrap.dart';
import '../filter.dart';
import '../remote_signing.dart';
import '../grupos_ocultos.dart';
import '../limites.dart';
import '../direct_message.dart';
import '../sesion.dart';

/// Atiende un mensaje COUNT ya decodificado: valida el query id y
/// los filtros (cantidad y valores según la configuración), exige
/// AUTH cuando algún filtro pide kinds privados y, si todo pasa,
/// responde `COUNT` con el conteo exacto y `approximate: false`.
/// Los rechazos van como `NOTICE` (sin query id usable) o
/// `CLOSED` con el query id acotado.
///
/// Handles an already decoded COUNT message: validates the query
/// id and the filters (count and values against the
/// configuration), requires AUTH when any filter asks for private
/// kinds and, when everything passes, replies `COUNT` with the
/// exact count and `approximate: false`. Rejections go out as
/// `NOTICE` (when there is no usable query id) or as `CLOSED`
/// with the bounded query id.
void alCount(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  if (mensaje.length < 3 || mensaje[1] is! String) {
    sesion.enviar(ws, ['NOTICE', 'error: COUNT sin query id o filtros']);
    return;
  }
  final queryId = mensaje[1] as String;
  if (queryId.isEmpty ||
      queryId.length > 64 ||
      mensaje.sublist(2).any((f) => f is! Map)) {
    sesion.enviar(ws, ['CLOSED', ecoAcotado(queryId), 'error: COUNT inválido']);
    return;
  }
  final crudos = mensaje.sublist(2);
  if (crudos.length > sesion.config.maxFiltros) {
    sesion.enviar(ws, [
      'CLOSED',
      ecoAcotado(queryId),
      'error: ${sesion.config.maxFiltros} filtros máximo por COUNT'
    ]);
    return;
  }
  for (final f in crudos) {
    final motivo =
        motivoFiltroInvalido(f as Map, sesion.config.maxValoresFiltro);
    if (motivo != null) {
      sesion.enviar(ws, ['CLOSED', ecoAcotado(queryId), motivo]);
      return;
    }
  }
  // Sin copias del mismo filtro: el COUNT exacto pagaba un OR
  // por copia (ver filter.dart).
  // No copies of the same filter: the exact COUNT paid one OR
  // per copy (see filter.dart).
  final filtros = Filter.withoutDuplicates([
    for (final f in crudos) Filter((f as Map).cast<String, dynamic>()),
  ]);
  // NIP-04/17/59/78/37/46/47: contar DM legacy kind 4, gift
  // wrap 1059/21059, 78/30078,
  // borradores 31234/1234/10013 o firma remota 24133 o billetera
  // 23194/23195/23196/23197 sin auth
  // revelaría cuántos privados ajenos hay; autenticado, el
  // portón SQL solo cuenta los propios/destinados (el 24133
  // efímero nunca se guarda: cuenta 0).
  // NIP-04/17/59/78/37/46/47: counting legacy DMs (kind 4), gift
  // wraps (1059/21059), app data (78/30078), drafts
  // (31234/1234/10013), remote signing (24133) or wallet events
  // (23194/23195/23196/23197) without AUTH would reveal how many
  // private events other people have; once authenticated, the
  // SQL gate only counts the ones owned by or addressed to that
  // user (the ephemeral 24133 is never stored: it counts 0).
  if (filtros.any((f) =>
          requestsGiftWrap(f.kinds) ||
          requestsDataApp(f.kinds) ||
          requestsDraft(f.kinds) ||
          requestsRemoteSigning(f.kinds) ||
          requestsWallet(f.kinds) ||
          requestsDirectMessage(f.kinds)) &&
      (sesion.autenticados[ws]?.isEmpty ?? true)) {
    sesion.emitirDesafio(ws);
    sesion.enviar(ws, [
      'CLOSED',
      ecoAcotado(queryId),
      'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
          'solo para su '
          'destinatario/dueño autenticado'
    ]);
    return;
  }
  sesion.enviar(ws, [
    'COUNT',
    ecoAcotado(queryId),
    {
      'count': () {
        final aut = sesion.autenticados[ws] ?? const <String>{};
        final ocultos = gruposOcultos(sesion, aut);
        return sesion.almacen.contar(filtros,
            autenticados: aut,
            ocultarGrupos: ocultos.mensajes,
            ocultarMetadatosGrupos: ocultos.metadatos);
      }(),
      'approximate': false
    },
  ]);
}
