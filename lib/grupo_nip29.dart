/// NIP-29 grupos basados en relay, núcleo gestionado.
///
/// Un grupo nace con kind 9007 (`create-group`): quien lo crea es
/// miembro y admin. El estado (miembros, roles, metadata) se
/// reconstruye de la secuencia canónica de moderación guardada
/// (9000/9001/9002/9005/9007/9010, en orden de inserción) y el
/// relay firma y republica 39000/39001/39002/39003 (y 39005 pins).
/// Roles con privilegio: `admin` (todo) y `moderator` (solo
/// delete-event); otros nombres se guardan sin privilegio.
///
/// Alcance honesto: sin subgrupos ni LiveKit (opcionales en la
/// spec; un 9002 con `parent`/`livekit` se rechaza `unsupported:`).
/// Un tag `h` sin grupo creado sigue siendo canal abierto tipo
/// NIP-C7: las reglas NIP-29 aplican a grupos gestionados. El
/// código de invitación (9009) no se guarda ni se difunde en
/// claro —solo su hash en tabla propia— para que leer el grupo
/// no regale la invitación; 9021/9022 tampoco se guardan, la
/// secuencia canónica es el 9000/9001 que emite el relay.
/// `previous` se valida si viene (debe existir acá), no se exige.
library;

/// La implementación vive en archivos por responsabilidad
/// (estado_grupo, cache_grupos, reconstruccion_grupo,
/// grupos_ocultos, porton_grupo, publicacion_grupo,
/// validacion_grupo, moderacion_grupo, membresia_grupo,
/// invitaciones_grupo, tags_grupo); este archivo solo los
/// re-exporta para quien importa el grupo entero.

export 'cache_grupos.dart';
export 'estado_grupo.dart';
export 'grupos_ocultos.dart';
export 'invitaciones_grupo.dart';
export 'membresia_grupo.dart';
export 'moderacion_grupo.dart';
export 'porton_grupo.dart';
export 'publicacion_grupo.dart';
export 'reconstruccion_grupo.dart';
export 'tags_grupo.dart';
export 'validacion_grupo.dart';
