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
///
/// NIP-29 relay-based groups, the managed core.
///
/// A group is born with kind 9007 (`create-group`): whoever
/// creates it is member and admin. The state (members, roles,
/// metadata) is rebuilt from the stored canonical moderation
/// sequence (9000/9001/9002/9005/9007/9010, in insertion
/// order) and the relay signs and republishes
/// 39000/39001/39002/39003 (and 39005 pins). Privileged roles:
/// `admin` (everything) and `moderator` (delete-event only);
/// other names are stored without privilege.
///
/// Honest scope: no subgroups and no LiveKit (both optional
/// in the spec; a 9002 carrying `parent`/`livekit` is
/// rejected as `unsupported:`). An `h` tag with no created
/// group stays an open NIP-C7-style channel: the NIP-29 rules
/// apply to managed groups. The invite code (9009) is neither
/// stored nor broadcast in the clear — only its hash, in its
/// own table — so reading the group does not give the invite
/// away; 9021/9022 are not stored either, the canonical
/// sequence is the 9000/9001 the relay emits. `previous` is
/// validated when present (it must exist here), never
/// required.
library;

/// La implementación vive en archivos por responsabilidad
/// (estado_grupo, cache_grupos, reconstruccion_grupo,
/// grupos_ocultos, porton_grupo, publicacion_grupo,
/// validacion_grupo, moderacion_grupo, membresia_grupo,
/// invitaciones_grupo, tags_grupo); este archivo solo los
/// re-exporta para quien importa el grupo entero.
///
/// The implementation lives in one file per responsibility
/// (estado_grupo, cache_grupos, reconstruccion_grupo,
/// grupos_ocultos, porton_grupo, publicacion_grupo,
/// validacion_grupo, moderacion_grupo, membresia_grupo,
/// invitaciones_grupo, tags_grupo); this file only re-exports
/// them for whoever imports the whole group feature at once.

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
