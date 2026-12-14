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
library;

import 'evento.dart';

/// Kinds de datos de app NIP-78.
const kindsDatosApp = {78, 30078};

bool esDatosApp(int kind) => kindsDatosApp.contains(kind);

/// ¿El filtro pide explícitamente datos de app? (sin kinds no
/// cuenta: un REQ amplio no se rechaza, el portón SQL oculta).
bool pideDatosApp(Iterable<int>? kinds) =>
    kinds != null && kinds.any(esDatosApp);

/// null si el evento está bien formado según NIP-78.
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
