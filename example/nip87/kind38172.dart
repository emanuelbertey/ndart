// NIP-87, kind 38172: Cashu mint announcement.
//
// The announcement is addressable: it replaces by author
// + kind + `d`, where `d` identifies the mint. Each `u`
// tag says how to connect (an http(s) URL for Cashu, with
// an optional `cashu` marker), `nuts` lists the supported
// NUT numbers as a comma-separated list, and `n` names
// the network. `content` is empty or kind-0-like JSON
// metadata. The relay only validates the shape: it does
// not connect to the mint or vouch for it, so clients
// should discover mints through people they trust.
// Fedimint uses kind 38173 with `fed11…` invite codes and
// a `modules` tag instead, and users recommend a mint
// with kind 38000.
//
// Run it from the package root:
//
//   dart run example/nip87/kind38172.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/mint_ecash.dart';

void main() {
  final mint = ClavesNostr.generar();

  final anuncio = Evento.crear(
    mint,
    kind: kindMintCashu,
    content: jsonEncode({'name': 'Mint de ejemplo'}),
    tags: [
      ['d', 'mint-ejemplo'],
      ['u', 'https://mint.ejemplo.com', 'cashu'],
      ['nuts', '1,2,3'],
      ['n', 'mainnet'],
    ],
  );
  print('kind: ${anuncio.kind}');
  print('valid: ${motivoMintEcashInvalido(anuncio) == null}');

  // No `u` tag: clients would not know how to connect.
  final sinConexion = Evento.crear(
    mint,
    kind: kindMintCashu,
    content: '',
    tags: [
      ['d', 'mint-ejemplo'],
    ],
  );
  print('no u: ${motivoMintEcashInvalido(sinConexion)}');

  // `modules` belongs to Fedimint announcements (38173),
  // not to a Cashu one.
  final otroTipo = Evento.crear(
    mint,
    kind: kindMintCashu,
    content: '',
    tags: [
      ['d', 'mint-ejemplo'],
      ['u', 'https://mint.ejemplo.com'],
      ['modules', 'mint,ln'],
    ],
  );
  print('modules: ${motivoMintEcashInvalido(otroTipo)}');
}
