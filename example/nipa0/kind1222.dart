// NIP-A0, kind 1222: a root voice message.
//
// The `content` is nothing but a direct http(s) URL to the
// short audio file (the spec suggests `audio/mp4`, up to
// 60 s); there is no text around it. An optional `imeta` tag
// (NIP-92) carries the preview data (`waveform`, `duration`),
// and when present its `url` must be the content URL and its
// `m` an audio type. Replies are kind 1244 and follow the
// NIP-22 root/parent tag structure. This example builds a
// kind 1222 event and checks its shape with the same
// validation the relay runs on the way in.
//
// Run it from the package root:
//
//   dart run example/nipa0/kind1222.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/voice.dart';

void main() {
  final autor = ClavesNostr.generar();
  const url = 'https://example.com/voice.m4a';

  final voz = Evento.crear(
    autor,
    kind: 1222,
    content: url,
    tags: [
      [
        'imeta',
        'url $url',
        'm audio/mp4',
        'waveform 0 7 35 8 100 100 49 8 4 16',
        'duration 8',
      ],
      ['t', 'greeting'],
    ],
  );

  print('kind: ${voz.kind}');
  print('content: ${voz.content}');
  // Null means well formed: direct audio URL plus a matching
  // imeta preview.
  print('rejection reason: ${invalidVoiceReason(voz)}');

  // Text around the URL is not allowed: content must be the
  // direct link and nothing else.
  final conTexto = Evento.crear(
    autor,
    kind: 1222,
    content: 'listen: $url',
  );
  print('text around url: ${invalidVoiceReason(conTexto)}');
}
