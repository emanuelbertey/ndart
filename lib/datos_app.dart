/// NIP-78, parte relay: datos arbitrarios de app, privados.
///
/// Kind 30078 (direccionable): el tag `d` nombra la app y el
/// contexto; content y demás tags son libres. Kind 78 (normal):
/// varios eventos del mismo tipo, agrupados por un tag único
/// que elige la app (la spec lo recomienda, no lo exige, así
/// que acá no se rechaza un 78 sin tag de grupo).
///
/// Lo que sí manda la spec para el relay (SHOULD): exigir
/// AUTH NIP-42 antes de aceptar o servir 78/30078, y servirlos
/// solo al dueño autenticado (misma pubkey que el autor). Eso
/// lo aplican evento_handler (aceptar + difusión en vivo),
/// req/count/neg_handler (pedir sin auth) y el portón SQL de
/// almacen_sqlite (servir/contar/reconciliar solo al dueño).
///
/// NIP-78, relay side: arbitrary, private app data.
///
/// Kind 30078 (addressable): the `d` tag names the app and
/// the context; content and the other tags are free-form.
/// Kind 78 (regular): several events of the same type,
/// grouped by a unique tag the app picks (the spec
/// recommends it but does not require it, so a kind 78
/// without a grouping tag is not rejected here).
///
/// What the spec does require of the relay (SHOULD):
/// demand NIP-42 AUTH before accepting or serving
/// 78/30078, and serve them only to the authenticated
/// owner (the same pubkey as the author). That is applied
/// by evento_handler (accepting plus live broadcast),
/// req/count/neg_handler (requesting without auth) and
/// the SQL gate in almacen_sqlite (serving, counting and
/// reconciling only for the owner).
library;

import 'evento.dart';

/// Kinds de datos de app NIP-78.
///
/// The NIP-78 app-data kinds.
const kindsDatosApp = {78, 30078};

/// Whether [kind] is one of the NIP-78 app-data kinds
/// (78 or 30078).
bool esDatosApp(int kind) => kindsDatosApp.contains(kind);

/// ¿El filtro pide explícitamente datos de app? (sin kinds no
/// cuenta: un REQ amplio no se rechaza, el portón SQL oculta).
///
/// Whether a filter explicitly asks for app data. A filter
/// without kinds does not count: a broad REQ is not
/// rejected, the SQL gate hides the events instead.
bool pideDatosApp(Iterable<int>? kinds) =>
    kinds != null && kinds.any(esDatosApp);

/// null si el evento está bien formado según NIP-78.
///
/// Null when the event is well formed under NIP-78;
/// otherwise the rejection reason. Only kind 30078 is
/// checked here: it must carry exactly one non-empty `d`
/// tag naming the app/context. Other kinds, including
/// kind 78, always return null.
String? motivoDatosAppInvalido(Evento evento) {
  if (evento.kind != 30078) return null;
  final ds = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'd') t,
  ];
  if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
    return 'invalid: kind 30078 exige un tag d no vacío con la '
        'app/contexto (NIP-78)';
  }
  return null;
}
