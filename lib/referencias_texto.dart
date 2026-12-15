/// NIP-27: referencias `nostr:` dentro del `content` legible
/// (kind 1, 30023, …). Es tratamiento de cliente sobre NIP-21:
/// al crear, la mención va como URI `nostr:<entidad NIP-19>` en
/// el texto y, solo si se quiere notificar al mencionado o que
/// la referencia cuente como respuesta, se agregan los tags
/// (`p` para perfiles, `q` de NIP-18 para eventos); sin tags la
/// mención vale igual y no notifica. Al leer, el cliente puede
/// reemplazar cada URI por un enlace o una vista previa.
///
/// El relay no exige nada de esto: una mención inválida en una
/// nota es texto libre y entra igual, y una válida sin tags
/// también. Lo que sí hace el relay es guardar/difundir la nota
/// y servirla por los filtros `#p`/`#q` de los tags que traiga.
///
/// NIP-27: `nostr:` references inside human-readable
/// `content` (kind 1, 30023, and the like). This is client
/// handling built on NIP-21: when writing, a mention goes
/// in the text as a `nostr:` URI holding a NIP-19 entity,
/// and tags are added only when the mentioned profile
/// should be notified or the reference should count as a
/// quote (`p` for profiles, the NIP-18 `q` for events);
/// without tags the mention still renders, it just does
/// not notify. When reading, a client can replace each
/// URI with a link or a preview.
///
/// The relay requires none of this: an invalid mention in
/// a note is free text and is accepted as is, and so is a
/// valid one without tags. What the relay does is store
/// and relay the note and serve it through the `#p`/`#q`
/// filters of whatever tags it carries.
library;

import 'nip19.dart';
import 'nip21.dart';

/// Una referencia válida hallada en un texto. [inicio]/[fin] son
/// índices de String de Dart (unidades UTF-16) sobre el texto
/// original: `texto.substring(inicio, fin) == uri`.
///
/// A valid reference found in a text. [inicio] and [fin]
/// are Dart String indexes (UTF-16 code units) into the
/// original text, so `texto.substring(inicio, fin) == uri`.
class ReferenciaTexto {
  /// Creates a reference spanning [inicio]..[fin] in its
  /// source text, with [uri] as written there and [entidad]
  /// as its decoded NIP-19 entity.
  const ReferenciaTexto(this.uri, this.inicio, this.fin, this.entidad);

  /// The `nostr:` URI exactly as it appears in the text.
  final String uri;

  /// Start index of [uri] in the original text.
  final int inicio;

  /// End index of [uri] in the original text (exclusive).
  final int fin;

  /// Entidad NIP-19 decodificada (nunca `nsec`: NIP-21 la excluye
  /// de la URI, así que tampoco es una referencia).
  ///
  /// The decoded NIP-19 entity, never an `nsec`: NIP-21
  /// keeps private keys out of the URI, so one is not a
  /// reference either.
  final Nip19 entidad;
}

bool _esAlfanumerico(int unidad) =>
    (unidad >= 0x30 && unidad <= 0x39) || // 0-9
    (unidad >= 0x41 && unidad <= 0x5a) || // A-Z
    (unidad >= 0x61 && unidad <= 0x7a); // a-z

/// Extrae las referencias `nostr:` válidas de [texto], en orden
/// de aparición y sin solapar. Lo que no valida —checksum tocado,
/// `nsec`, entidad desconocida, código NIP-19 pelado sin el
/// prefijo `nostr:`— no es referencia: queda como texto libre,
/// como pide la spec para clientes sin autocompletado. La
/// puntuación pegada (`(nostr:npub1…).`, comas) no forma parte
/// de la URI porque no es charset bech32; una letra pegada al
/// final sí la invalida entera (ya es otro código, no este).
///
/// Extracts the valid `nostr:` references from [texto], in
/// order of appearance and without overlap. Anything that
/// does not validate — a touched checksum, an `nsec`, an
/// unknown entity, or a bare NIP-19 code without the
/// `nostr:` prefix — is not a reference and stays free
/// text, as the spec asks of clients without
/// autocomplete. Attached punctuation (parentheses,
/// commas) is not part of the URI because it is outside
/// the bech32 charset, while a letter stuck to the end
/// invalidates the whole thing: it is a different code,
/// not this one.
List<ReferenciaTexto> extraerReferencias(String texto) {
  final referencias = <ReferenciaTexto>[];
  final minusculas = texto.toLowerCase();
  var desde = 0;
  while (true) {
    final inicio = minusculas.indexOf('nostr:', desde);
    if (inicio < 0) break;
    // Pegado a una palabra (`xnostr:…`) no es una URI suelta.
    // Glued to a word, it is not a standalone URI.
    if (inicio > 0 && _esAlfanumerico(texto.codeUnitAt(inicio - 1))) {
      desde = inicio + 1;
      continue;
    }
    var fin = inicio + 'nostr:'.length;
    while (fin < texto.length && _esAlfanumerico(texto.codeUnitAt(fin))) {
      fin++;
    }
    final uri = texto.substring(inicio, fin);
    try {
      referencias
          .add(ReferenciaTexto(uri, inicio, fin, decodificarUriNostr(uri)));
      desde = fin;
    } on FormatException {
      // Texto libre: seguir buscando después del prefijo, por si
      // adentro o después viene una referencia de verdad.
      // Free text: keep scanning after the prefix, in case
      // a real reference follows inside or after it.
      desde = inicio + 'nostr:'.length;
    }
  }
  return referencias;
}

/// Tags para notificar las referencias de [texto], sin repetir y
/// en orden de aparición: `p` con la pubkey para `npub`/
/// `nprofile`, `q` de NIP-18 para `note`/`nevent` (id, hint de
/// relay y autor si la entidad los trae) y para `naddr`
/// (coordenada `kind:autor:d` y hint). `nrelay` no menciona a
/// nadie ni cita un evento: no lleva tag. Son opcionales (spec):
/// sin ellos la mención se ve igual, solo no notifica.
///
/// Tags that notify the references in [texto], deduplicated
/// and in order of appearance: `p` with the pubkey for
/// `npub`/`nprofile`, and the NIP-18 `q` for `note`/
/// `nevent` (id, plus the relay hint and author when the
/// entity carries them) and for `naddr` (the
/// `kind:author:d` coordinate and hint). An `nrelay`
/// mentions nobody and quotes no event, so it gets no tag.
/// The tags are optional per the spec: without them the
/// mention renders the same, it just does not notify.
List<List<String>> tagsParaReferencias(String texto) {
  final tags = <List<String>>[];
  final vistos = <String>{};
  void agregar(List<String> tag) {
    if (vistos.add(tag.join('\x00'))) tags.add(tag);
  }

  for (final ref in extraerReferencias(texto)) {
    final e = ref.entidad;
    switch (e.tipo) {
      case 'npub':
      case 'nprofile':
        agregar(['p', e.especial]);
      case 'note':
        agregar(['q', e.especial]);
      case 'nevent':
        agregar([
          'q',
          e.especial,
          if (e.relays.isNotEmpty || e.autor != null)
            e.relays.isNotEmpty ? e.relays.first : '',
          if (e.autor != null) e.autor!,
        ]);
      case 'naddr':
        agregar([
          'q',
          '${e.kind}:${e.autor}:${e.especial}',
          if (e.relays.isNotEmpty) e.relays.first,
        ]);
      // nrelay: sin tag, ver arriba. No tag, see above.
    }
  }
  return tags;
}

/// Reemplaza cada referencia válida por lo que devuelva
/// [reemplazo] (p. ej. `@nombre` o un enlace del cliente lector)
/// y deja el resto del texto intacto, menciones inválidas
/// incluidas.
///
/// Replaces each valid reference with whatever [reemplazo]
/// returns for it (for example a display name or a link
/// built by the reading client) and leaves the rest of
/// the text untouched, invalid mentions included.
String reemplazarReferencias(
    String texto, String Function(ReferenciaTexto) reemplazo) {
  final referencias = extraerReferencias(texto);
  if (referencias.isEmpty) return texto;
  final salida = StringBuffer();
  var desde = 0;
  for (final ref in referencias) {
    salida.write(texto.substring(desde, ref.inicio));
    salida.write(reemplazo(ref));
    desde = ref.fin;
  }
  salida.write(texto.substring(desde));
  return salida.toString();
}
