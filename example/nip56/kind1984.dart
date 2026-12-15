// NIP-56, kind 1984: reporting objectionable content.
//
// A report always names the reported pubkey in a `p` tag, and
// the report type (nudity, malware, profanity, illegal, spam,
// impersonation or other) rides as the third element of the
// reported `e`, `p` or `x` tag. Reporting a note adds its `e`
// tag; reporting a media blob adds an `x` tag with the blob
// hash, the `e` of the event that contains it, and optionally
// a `server` tag with the media server URL. Optional `L`/`l`
// tags (NIP-32) qualify the report with a label ontology.
//
// The relay only validates the shape and stores, broadcasts
// and filters reports by `#p`/`#e`/`#x`/`#l`. It never
// moderates automatically on them: reports can be forged, so
// an admin decides (for example through NIP-86).
//
// Run it from the package root:
//
//   dart run example/nip56/kind1984.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/reporte.dart';

void main() {
  final autora = ClavesNostr.generar();
  final lector = ClavesNostr.generar();
  final nota = Evento.crear(autora, kind: 1, content: 'hola');

  // Reporting a note: the type goes in the `e` tag and the
  // reported author in `p`.
  final deNota = Evento.crear(
    lector,
    kind: 1984,
    content: 'this note is spam',
    tags: [
      ['e', nota.id, 'spam'],
      ['p', nota.pubkey],
    ],
  );
  print('note report: ${motivoReporteInvalido(deNota) ?? 'ok'}');

  // Reporting a profile: the type goes in the `p` tag, with
  // optional NIP-32 `L`/`l` labels.
  final dePerfil = Evento.crear(
    lector,
    kind: 1984,
    content: '',
    tags: [
      ['p', autora.publica, 'impersonation'],
      ['L', 'social.nos.ontology'],
      ['l', 'NS-imp', 'social.nos.ontology'],
    ],
  );
  print('profile report: ${motivoReporteInvalido(dePerfil) ?? 'ok'}');

  // Reporting a blob: `x` is its hash and needs the `e` of
  // the event that contains it; `server` names the host.
  final deBlob = Evento.crear(
    lector,
    kind: 1984,
    content: 'malware in the attachment',
    tags: [
      ['x', 'a' * 64, 'malware'],
      ['e', nota.id, 'malware'],
      ['p', nota.pubkey],
      ['server', 'https://media.example.com/blob.bin'],
    ],
  );
  print('blob report: ${motivoReporteInvalido(deBlob) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: no `p`
  // tag, no report type, an invented type, and an `x` blob
  // hash without the containing event's `e`.
  final sinP = Evento.crear(
    lector,
    kind: 1984,
    content: '',
    tags: [
      ['e', nota.id, 'spam'],
    ],
  );
  print('no p tag: ${motivoReporteInvalido(sinP)}');

  final sinTipo = Evento.crear(
    lector,
    kind: 1984,
    content: '',
    tags: [
      ['e', nota.id],
      ['p', nota.pubkey],
    ],
  );
  print('no type: ${motivoReporteInvalido(sinTipo)}');

  final tipoInventado = Evento.crear(
    lector,
    kind: 1984,
    content: '',
    tags: [
      ['p', autora.publica, 'feo'],
    ],
  );
  print('invented type: ${motivoReporteInvalido(tipoInventado)}');

  final blobSinE = Evento.crear(
    lector,
    kind: 1984,
    content: '',
    tags: [
      ['x', 'a' * 64, 'malware'],
      ['p', nota.pubkey],
    ],
  );
  print('blob without e: ${motivoReporteInvalido(blobSinE)}');

  // The valid types, for a client building a report picker.
  print('report types: ${tiposReporte.join(', ')}');
}
