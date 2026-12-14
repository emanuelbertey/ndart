/// Invitaciones NIP-29 (9009/9021): el código nunca se guarda
/// ni se difunde en claro, solo su hash en tabla propia, para
/// que leer el grupo no regale la invitación.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'sesion.dart';

void asegurarInvitesGrupo(Sesion sesion) {
  sesion.almacen.db.execute('''
    CREATE TABLE IF NOT EXISTS nip29_invites (
      grupo TEXT NOT NULL, hash TEXT NOT NULL, usado INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (grupo, hash))''');
}

String hashInviteGrupo(String grupo, String codigo) =>
    sha256.convert(utf8.encode('$grupo\u0000$codigo')).toString();
