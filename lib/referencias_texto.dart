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
library;

import 'nip19.dart';
import 'nip21.dart';

/// Una referencia válida hallada en un texto. [inicio]/[fin] son
/// índices de String de Dart (unidades UTF-16) sobre el texto
/// original: `texto.substring(inicio, fin) == uri`.
class ReferenciaTexto {
  const ReferenciaTexto(this.uri, this.inicio, this.fin, this.entidad);

  final String uri;
  final int inicio;
  final int fin;

  /// Entidad NIP-19 decodificada (nunca `nsec`: NIP-21 la excluye
  /// de la URI, así que tampoco es una referencia).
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
List<ReferenciaTexto> extraerReferencias(String texto) {
  final referencias = <ReferenciaTexto>[];
  final minusculas = texto.toLowerCase();
  var desde = 0;
  while (true) {
    final inicio = minusculas.indexOf('nostr:', desde);
    if (inicio < 0) break;
    // Pegado a una palabra (`xnostr:…`) no es una URI suelta.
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
      // nrelay: sin tag, ver arriba.
    }
  }
  return tags;
}

/// Reemplaza cada referencia válida por lo que devuelva
/// [reemplazo] (p. ej. `@nombre` o un enlace del cliente lector)
/// y deja el resto del texto intacto, menciones inválidas
/// incluidas.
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
