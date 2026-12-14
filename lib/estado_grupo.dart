/// Estado de un grupo NIP-29 reconstruido de su secuencia de
/// moderación: miembros, roles, metadata, flags y pins.
library;

import 'evento.dart';

const hex64Grupo = r'^[0-9a-f]{64}$';
const rolesPrivilegiadosGrupo = {'admin', 'moderator'};
const flagsGrupo = {'private', 'restricted', 'hidden', 'closed'};
const camposGrupo = {'name', 'picture', 'banner', 'about'};

class EstadoGrupo {
  EstadoGrupo(this.id);
  final String id;
  bool existe = false;
  final miembros = <String>{};
  final roles = <String, Set<String>>{};
  final campos = <String, String>{};
  final flags = <String>{};
  List<int>? supportedKinds;
  final pins = <List<String>>[];

  bool get privado => flags.contains('private');
  bool get restringido => flags.contains('restricted');
  bool get oculto => flags.contains('hidden');
  bool get cerrado => flags.contains('closed');
  bool esAdmin(String pubkey) => roles[pubkey]?.contains('admin') ?? false;
  bool esModerador(String pubkey) =>
      esAdmin(pubkey) || (roles[pubkey]?.contains('moderator') ?? false);
}

/// Aplica la metadata completa de un 9002/39000/9007 sobre
/// [estado]: campos, flags y supported_kinds quedan como dice
/// el evento (lo que no viene, se va).
void aplicarMetadataGrupo(EstadoGrupo estado, Evento e) {
  estado.campos.clear();
  estado.flags.clear();
  estado.supportedKinds = null;
  for (final t in e.tags) {
    if (t.isEmpty) continue;
    if (camposGrupo.contains(t[0]) && t.length >= 2) {
      estado.campos[t[0]] = t[1];
    } else if (flagsGrupo.contains(t[0])) {
      estado.flags.add(t[0]);
    } else if (t[0] == 'supported_kinds') {
      estado.supportedKinds = [
        for (final v in t.sublist(1))
          if (int.tryParse(v) != null) int.parse(v),
      ];
    }
  }
}
