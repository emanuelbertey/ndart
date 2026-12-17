// NIP-77, kind 1: reconciling a set of notes with Negentropy.
//
// Two peers each hold some kind 1 notes, identified only by
// (created_at, id) records. Instead of listing every id, they
// exchange Negentropy messages (the binary payloads carried by
// NEG-OPEN / NEG-MSG) until each side learns which ids it has
// that the other lacks (have) and which it needs (need).
//
// Run it from the package root:
//
//   dart run example/nip77/kind1.dart

import 'dart:typed_data';

import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';

RegistroNegentropy nota(int createdAt, String idHex) =>
    RegistroNegentropy.hex(createdAt, idHex);

void main() {
  final a = Negentropy([
    nota(1700000000, 'aa' * 32),
    nota(1700000100, 'bb' * 32),
    nota(1700000200, 'cc' * 32),
  ]);
  final b = Negentropy([
    nota(1700000100, 'bb' * 32),
    nota(1700000200, 'cc' * 32),
    nota(1700000300, 'dd' * 32),
  ]);

  // A opens; then each reply is fed to the other side until
  // a side answers null, meaning its ranges are all resolved.
  Uint8List? mensaje = a.initiate();
  var turnoDeB = true;
  while (mensaje != null) {
    final lado = turnoDeB ? b : a;
    final r = lado.reconcile(mensaje);
    for (final id in r.have) {
      print('${turnoDeB ? 'B' : 'A'} has, peer lacks: ${bytesToHex(id)}');
    }
    for (final id in r.need) {
      print('${turnoDeB ? 'B' : 'A'} needs: ${bytesToHex(id)}');
    }
    mensaje = r.respuesta;
    turnoDeB = !turnoDeB;
  }
  print('reconciled: A holds ${a.recordCount} notes, B holds ${b.recordCount}');
}
