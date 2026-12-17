/// NIP-A0 Mensajes de voz, parte relay: kind 1222 es el
/// mensaje raíz y kind 1244 la respuesta, pensados para
/// audios cortos (la spec sugiere hasta 60 s, SHOULD del
/// cliente que publica; el relay no descarga el audio ni
/// mide su duración).
///
/// Forma de la spec: el `content` MUST ser una URL directa
/// al archivo de audio (http/https, sin texto alrededor);
/// el formato SHOULD es `audio/mp4` (.m4a AAC/Opus) y los
/// clientes MAY aceptar ogg/webm/mpeg, así que no se exige
/// extensión ni MIME concreto. El tag `imeta` (NIP-92) es
/// opcional para la vista previa (`waveform`/`duration`,
/// cuya forma ya valida imeta.dart); si viene, su `url`
/// tiene que ser la del content —es la vista previa de ese
/// audio, no de otro— y su `m`, si viene, de audio.
///
/// La respuesta 1244 MUST seguir la estructura de NIP-22:
/// raíz en mayúsculas (`E`/`A`/`I` con `K` y `P`) y padre
/// directo en minúsculas (`e`/`a`/`i` con `k` y `p`). En
/// primer nivel raíz y padre son el mismo mensaje; en una
/// respuesta anidada el padre es otra voz (1222/1244) o un
/// comentario 1111 del hilo. Así el hilo se pide por
/// `#E`/`#A`/`#I` y las respuestas directas por `#e`.
/// Tags de otros NIP (`t`, `g`…) pasan como en cualquier
/// kind. Forma inválida se rechaza y no se guarda.
///
/// NIP-A0 voice messages, relay side: kind 1222 is the root
/// message and kind 1244 the reply, meant for short audio
/// (the spec suggests up to 60 s, a SHOULD for the publishing
/// client; the relay neither downloads the audio nor measures
/// its duration).
///
/// Spec shape: `content` MUST be a direct URL to the audio
/// file (http/https, no text around it); the SHOULD format is
/// `audio/mp4` (.m4a AAC/Opus) and clients MAY accept
/// ogg/webm/mpeg, so no specific extension or MIME type is
/// required. The `imeta` tag (NIP-92) is optional preview
/// data (`waveform`/`duration`, whose shape imeta.dart already
/// validates); when present, its `url` must be the content
/// URL — it previews that audio, not another one — and its
/// `m`, when present, must be an audio type.
///
/// A 1244 reply MUST follow the NIP-22 structure: root in
/// uppercase (`E`/`A`/`I` with `K` and `P`) and direct parent
/// in lowercase (`e`/`a`/`i` with `k` and `p`). At the top
/// level root and parent are the same message; in a nested
/// reply the parent is another voice message (1222/1244) or a
/// 1111 comment in the thread. That way the thread is queried
/// by `#E`/`#A`/`#I` and direct replies by `#e`. Tags from
/// other NIPs (`t`, `g`, ...) pass as on any kind. An invalid
/// shape is rejected and not stored.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _kindNumerico = RegExp(r'^(0|[1-9]\d*)$');
final _tipoExterno = RegExp(r'^[A-Za-z0-9][A-Za-z0-9:._/-]*$');

bool _urlAudio(String valor) {
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Un ámbito (raíz o padre) ya validado, para cruzarlos.
/// One already-validated scope (root or parent), to cross-check them.
class _Ambito {
  _Ambito(this.letra, this.valor, this.kind);
  final String letra;
  final String valor;
  final String kind;

  bool mismoObjeto(_Ambito otro) =>
      letra.toLowerCase() == otro.letra.toLowerCase() &&
      valor == otro.valor &&
      kind == otro.kind;
}

/// Valida un nivel NIP-22 de la respuesta 1244.
/// Validates one NIP-22 level of a 1244 reply.
({_Ambito? ambito, String? motivo}) _nivel(Evento evento,
    {required bool raiz}) {
  final letras = raiz ? const ['E', 'A', 'I'] : const ['e', 'a', 'i'];
  final letraKind = raiz ? 'K' : 'k';
  final letraAutor = raiz ? 'P' : 'p';
  final nombre = raiz ? 'raíz' : 'padre';
  final delNombre = raiz ? 'de la raíz' : 'del padre';
  List<List<String>> tags(String n) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == n) t
      ];

  final ambitos = [for (final l in letras) ...tags(l)];
  if (ambitos.length != 1) {
    return (
      ambito: null,
      motivo: 'invalid: respuesta de voz kind 1244 debe tener '
          'exactamente un ámbito $nombre (${letras.join('/')}), '
          'tiene ${ambitos.length} (NIP-A0/NIP-22)'
    );
  }
  final ambito = ambitos.single;
  final letra = ambito[0];
  if (ambito.length < 2 || ambito[1].isEmpty) {
    return (
      ambito: null,
      motivo: 'invalid: tag $letra de respuesta de voz sin valor '
          '(NIP-A0/NIP-22)'
    );
  }
  final valor = ambito[1];

  final kinds = tags(letraKind);
  if (kinds.length != 1 || kinds.single.length < 2) {
    return (
      ambito: null,
      motivo: 'invalid: respuesta de voz kind 1244 debe tener '
          'exactamente un tag $letraKind con el kind/tipo '
          '$delNombre (NIP-A0/NIP-22)'
    );
  }
  final kind = kinds.single[1];

  final autores = tags(letraAutor);
  for (final t in autores) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraAutor de respuesta de voz no '
            'es pubkey hex64 (NIP-A0/NIP-22)'
      );
    }
  }
  final pubs = [for (final t in autores) t[1]];

  if (letra.toLowerCase() == 'i') {
    // Ámbito externo (NIP-73): K/k es el tipo, no un kind.
    // External scope (NIP-73): K/k is the type, not a kind.
    if (_kindNumerico.hasMatch(kind) || !_tipoExterno.hasMatch(kind)) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraKind de respuesta de voz '
            'externa debe ser el tipo NIP-73 (p. ej. web), no '
            '"$kind" (NIP-A0/NIP-22)'
      );
    }
    return (ambito: _Ambito(letra, valor, kind), motivo: null);
  }

  if (!_kindNumerico.hasMatch(kind) || int.parse(kind) > 65535) {
    return (
      ambito: null,
      motivo: 'invalid: tag $letraKind de respuesta de voz no es '
          'kind numérico (NIP-A0/NIP-22)'
    );
  }
  if (pubs.isEmpty) {
    return (
      ambito: null,
      motivo: 'invalid: respuesta de voz kind 1244 sin tag '
          '$letraAutor con el autor $delNombre (NIP-A0/NIP-22)'
    );
  }

  if (letra.toLowerCase() == 'e') {
    if (!_hex64.hasMatch(valor)) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letra de respuesta de voz no es '
            'id hex64 (NIP-A0/NIP-22)'
      );
    }
    if (ambito.length >= 4 && ambito[3].isNotEmpty) {
      if (!_hex64.hasMatch(ambito[3])) {
        return (
          ambito: null,
          motivo: 'invalid: pubkey hint del tag $letra no es '
              'hex64 (NIP-A0/NIP-22)'
        );
      }
      if (!pubs.contains(ambito[3])) {
        return (
          ambito: null,
          motivo: 'invalid: pubkey hint del tag $letra no coincide '
              'con ningún tag $letraAutor (NIP-A0/NIP-22)'
        );
      }
    }
  } else {
    final coord = _coordenada.firstMatch(valor);
    if (coord == null) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letra de respuesta de voz no es '
            'coordenada kind:pubkey:d (NIP-A0/NIP-22)'
      );
    }
    if (coord.group(1) != kind) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraKind "$kind" no coincide con '
            'el kind de la coordenada $letra (NIP-A0/NIP-22)'
      );
    }
    if (!pubs.contains(coord.group(2))) {
      return (
        ambito: null,
        motivo: 'invalid: tag $letraAutor no es el autor de la '
            'coordenada $letra (NIP-A0/NIP-22)'
      );
    }
  }
  return (ambito: _Ambito(letra, valor, kind), motivo: null);
}

/// null si no es mensaje de voz o si está bien formado.
///
/// Returns null when [evento] is not a voice message or is
/// well formed; otherwise the rejection reason for the
/// kind 1222/1244 event.
String? invalidVoiceReason(Evento evento) {
  if (evento.kind != 1222 && evento.kind != 1244) return null;
  if (!_urlAudio(evento.content)) {
    return 'invalid: mensaje de voz kind ${evento.kind} debe '
        'tener por content la URL http(s) directa al audio '
        '(NIP-A0)';
  }
  // imeta opcional (forma ya validada por imeta.dart): es la
  // vista previa de este audio, url idéntica y m de audio.
  // Optional imeta (shape already validated by imeta.dart): it
  // previews this audio, so same url and an audio m.
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'imeta') continue;
    for (final entrada in t.skip(1)) {
      final corte = entrada.indexOf(' ');
      // forma: lo juzga imeta.dart / shape: imeta.dart judges it
      if (corte <= 0) continue;
      final clave = entrada.substring(0, corte);
      final valor = entrada.substring(corte + 1);
      if (clave == 'url' && valor != evento.content) {
        return 'invalid: imeta de mensaje de voz con url distinta '
            'del content (NIP-A0)';
      }
      if (clave == 'm' && !valor.startsWith('audio/')) {
        return 'invalid: imeta de mensaje de voz con m no de '
            'audio: $valor (NIP-A0)';
      }
    }
  }
  if (evento.kind == 1222) return null;

  // 1244: estructura NIP-22 completa. / full NIP-22 structure.
  final raiz = _nivel(evento, raiz: true);
  if (raiz.motivo != null) return raiz.motivo;
  final padre = _nivel(evento, raiz: false);
  if (padre.motivo != null) return padre.motivo;
  if (!raiz.ambito!.mismoObjeto(padre.ambito!) &&
      !const {'1222', '1244', '1111'}.contains(padre.ambito!.kind)) {
    return 'invalid: respuesta de voz kind 1244 con padre '
        'distinto de la raíz que no es otra voz ni comentario '
        'k=1222/1244/1111 (NIP-A0/NIP-22)';
  }
  return null;
}
