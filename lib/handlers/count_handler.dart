/// Handler for the COUNT message (NIP-45): counts the events that
/// match the filters (OR across filters, without duplicates) and
/// replies only once. It is not a subscription: it keeps no state
/// and streams nothing live, so it consumes no subscription quota.
/// The count is exact in SQLite (`approximate: false`); the
/// optional HyperLogLog from the NIP is not emitted. When it is
/// rejected, the reply is `CLOSED`, as NIP-45 requires.
library;

import '../ws_connection.dart';

import '../wallet.dart';
import '../draft.dart';
import '../app_data.dart';
import '../gift_wrap.dart';
import '../filter.dart';
import '../remote_signing.dart';
import '../hidden_groups.dart';
import '../limits.dart';
import '../direct_message.dart';
import '../session.dart';

/// Handles an already decoded COUNT message: validates the query
/// id and the filters (count and values against the
/// configuration), requires AUTH when any filter asks for private
/// kinds and, when everything passes, replies `COUNT` with the
/// exact count and `approximate: false`. Rejections go out as
/// `NOTICE` (when there is no usable query id) or as `CLOSED`
/// with the bounded query id.
Future<void> handleCount(
  Session session,
  WsConnection ws,
  List<dynamic> message,
) async {
  if (message.length < 3 || message[1] is! String) {
    session.send(ws, ['NOTICE', 'error: COUNT sin query id o filtros']);
    return;
  }
  final queryId = message[1] as String;
  if (queryId.isEmpty ||
      queryId.length > 64 ||
      message.sublist(2).any((f) => f is! Map)) {
    session.send(ws, ['CLOSED', boundedEcho(queryId), 'error: COUNT inválido']);
    return;
  }
  final rawFilters = message.sublist(2);
  if (rawFilters.length > session.config.maxFilters) {
    session.send(ws, [
      'CLOSED',
      boundedEcho(queryId),
      'error: ${session.config.maxFilters} filtros máximo por COUNT',
    ]);
    return;
  }
  for (final f in rawFilters) {
    final reason = invalidFilterReason(
      f as Map,
      session.config.maxFilterValues,
    );
    if (reason != null) {
      session.send(ws, ['CLOSED', boundedEcho(queryId), reason]);
      return;
    }
  }
  // No copies of the same filter: the exact COUNT paid one OR
  // per copy (see filter.dart).
  final filters = Filter.withoutDuplicates([
    for (final f in rawFilters) Filter((f as Map).cast<String, dynamic>()),
  ]);
  // NIP-04/17/59/78/37/46/47: counting legacy DMs (kind 4), gift
  // wraps (1059/21059), app data (78/30078), drafts
  // (31234/1234/10013), remote signing (24133) or wallet events
  // (23194/23195/23196/23197) without AUTH would reveal how many
  // private events other people have; once authenticated, the
  // SQL gate only counts the ones owned by or addressed to that
  // user (the ephemeral 24133 is never stored: it counts 0).
  if (session.config.privateEvents &&
      filters.any(
        (f) =>
            requestsGiftWrap(f.kinds) ||
            requestsDataApp(f.kinds) ||
            requestsDraft(f.kinds) ||
            requestsRemoteSigning(f.kinds) ||
            requestsWallet(f.kinds) ||
            requestsDirectMessage(f.kinds),
      ) &&
      (session.authenticated[ws]?.isEmpty ?? true)) {
    session.issueChallenge(ws);
    session.send(ws, [
      'CLOSED',
      boundedEcho(queryId),
      'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
          'solo para su '
          'destinatario/dueño autenticado',
    ]);
    return;
  }
  // A count-cache miss under contention scans on a
  // reader isolate instead of serializing here
  // (session.reqCount); a hit and every fallback answer
  // on this isolate exactly as before.
  final authenticated = session.authenticated[ws] ?? const <String>{};
  final hidden = hiddenGroups(session, authenticated);
  final count = await session.reqCount(
    filters,
    asker: ws,
    authenticated: authenticated,
    hideGroups: hidden.messages,
    hideGroupMetadata: hidden.metadata,
  );
  session.send(ws, [
    'COUNT',
    boundedEcho(queryId),
    {'count': count, 'approximate': false},
  ]);
}
