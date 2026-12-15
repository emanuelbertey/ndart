// NIP-A4, kind 24: public message.
//
// Plain text in `content` addressed to one or more
// recipients in `p` tags (an optional ws/wss relay hint
// may follow each pubkey). It is truly public: anyone
// can read it, so it is not a private DM (that is the
// kind 14 rumor inside NIP-17 gift wraps). There are no
// threads either: an `e` tag is forbidden, because a
// kind 24 never replies to another event; quote with a
// `q` tag (NIP-18) instead. The relay only validates
// the shape, stores and broadcasts, and serves it by
// `#p` for the notifications screen.
//
// Run it from the package root:
//
//   dart run example/nipa4/kind24.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/mensaje_publico.dart';

void main() {
  final ana = ClavesNostr.generar();
  final beto = ClavesNostr.generar();

  final aviso = Evento.crear(
    ana,
    kind: 24,
    content: 'hola beto, esto lo puede leer cualquiera',
    tags: [
      ['p', beto.publica, 'wss://relay.example.com'],
    ],
  );
  print('kind: ${aviso.kind}');
  print('valid: ${motivoMensajePublicoInvalido(aviso) == null}');

  // An `e` tag would make it a reply: rejected.
  final respuesta = Evento.crear(
    ana,
    kind: 24,
    content: 'respondiendo',
    tags: [
      ['p', beto.publica],
      ['e', aviso.id],
    ],
  );
  print('with e tag: ${motivoMensajePublicoInvalido(respuesta)}');

  // No recipient at all: also rejected.
  final sinDestino = Evento.crear(ana, kind: 24, content: 'hola?');
  print('no recipient: ${motivoMensajePublicoInvalido(sinDestino)}');
}
