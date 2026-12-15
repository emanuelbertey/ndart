/// NIP-37 borradores, parte relay: almacenamiento cifrado de
/// eventos sin firmar, solo para su autor.
///
/// Kind 31234 (direccionable): el borrador es un evento sin
/// firmar de otro kind, JSON-stringificado y cifrado NIP-44 a la
/// propia pubkey en `content`; el tag `d` identifica el
/// borrador (reemplaza al editar) y el tag `k` —requerido—
/// dice de qué kind es el borrador, para que el cliente lo
/// rutee sin descifrar. `expiration` NIP-40 es recomendado
/// (90 días en el ejemplo de la spec) y lo aplica expiracion.dart.
/// Un `content` vacío señala borrador borrado: entra igual
/// (reemplaza al anterior con el mismo `d`) y es la señal que
/// los demás dispositivos del autor leen. Content en texto
/// plano se rechaza: sería el borrador sin cifrar.
///
/// Kind 1234 checkpoint: historial de revisiones de un 31234,
/// atado por un único tag `a` a la coordenada
/// `31234:<pubkey>:<d>` del padre —la pubkey tiene que ser la
/// del autor, un checkpoint de borrador ajeno no tiene sentido
/// y filtraría que ese borrador existe— y `content` NIP-44 como
/// el padre. `k` opcional con la misma forma que en 31234.
///
/// Kind 10013 (reemplazable): relays preferidos para contenido
/// privado. La lista va en tags privados cifrados NIP-44 en
/// `content` (la spec lo exige MUST); un tag `relay` público
/// filtraría justamente los relays privados, así que se
/// rechaza, y fuera de `-`/`nonce`/`expiration` no van tags
/// públicos. Publicarlo en los relays write del autor es
/// asunto del cliente (eso es NIP-65, fuera por orden de
/// Emanuel); acá solo se guarda y se sirve.
///
/// Privacidad (recomendación de la spec para relays de
/// almacenamiento privado: AUTH NIP-42 y servir solo a quien lo
/// subió): los tres kinds solo los publica su autor autenticado
/// y solo se le sirven a él en REQ/COUNT/negentropy/difusión,
/// como los datos de app NIP-78. Eso lo aplican evento_handler,
/// req/count/neg_handler y el portón SQL de almacen_sqlite.
/// El relay no descifra nada: valida la forma del payload
/// NIP-44 v2 sin tener las claves.
///
/// NIP-37 drafts, relay side: encrypted storage of unsigned
/// events, for their author only.
///
/// Kind 31234 (addressable): the draft is an unsigned event
/// of another kind, JSON-stringified and NIP-44-encrypted to
/// the author's own pubkey in `content`; the `d` tag
/// identifies the draft (editing replaces it) and the
/// required `k` tag says which kind the draft is, so the
/// client can route it without decrypting. A NIP-40
/// `expiration` tag is recommended (90 days in the spec's
/// example) and is applied by expiracion.dart. Empty
/// `content` signals a deleted draft: it is still accepted
/// (replacing the previous one with the same `d`) and is the
/// signal the author's other devices read. Plaintext
/// `content` is rejected: it would be the unencrypted draft.
///
/// Kind 1234 checkpoint: revision history of a 31234, bound
/// by a single `a` tag to the parent's
/// `31234:pubkey:d` coordinate -- the pubkey must be the
/// author's, since a checkpoint of someone else's draft
/// makes no sense and would leak that the draft exists --
/// with NIP-44 `content` like the parent. An optional `k`
/// tag has the same shape as in 31234.
///
/// Kind 10013 (replaceable): preferred relays for private
/// content. The list goes in private tags NIP-44-encrypted
/// in `content` (the spec makes this a MUST); a public
/// `relay` tag would leak exactly those private relays, so
/// it is rejected, and no public tags are allowed beyond
/// `-`, `nonce`, and `expiration`. Publishing it to the
/// author's write relays is the client's job (that is
/// NIP-65); here it is only stored and served.
///
/// Privacy (the spec's recommendation for private-storage
/// relays: NIP-42 AUTH, serving only whoever uploaded it):
/// all three kinds may only be published by their
/// authenticated author and are only served back to that
/// author in REQ, COUNT, negentropy, and live broadcast,
/// like NIP-78 app data. That is enforced by
/// evento_handler, the req/count/neg handlers, and the SQL
/// gate in almacen_sqlite. The relay decrypts nothing: it
/// validates the shape of the NIP-44 v2 payload without
/// holding any keys.
library;

import 'evento.dart';
import 'nip44.dart';

/// Kinds privados NIP-37.
///
/// The private NIP-37 kinds: draft (31234), checkpoint
/// (1234), and private relay list (10013).
const kindsBorrador = {31234, 1234, 10013};

/// Whether [kind] is one of the private NIP-37 kinds in
/// [kindsBorrador].
bool esBorrador(int kind) => kindsBorrador.contains(kind);

/// ¿El filtro pide explícitamente borradores? (sin kinds no
/// cuenta: un REQ amplio no se rechaza, el portón SQL oculta).
///
/// Whether a filter explicitly asks for drafts. A filter
/// without kinds does not count: a broad REQ is not
/// rejected, the SQL gate just hides the drafts.
bool pideBorrador(Iterable<int>? kinds) =>
    kinds != null && kinds.any(esBorrador);

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _kindCanonico = RegExp(r'^(0|[1-9]\d*)$');

/// Tags `k` de kind borrador: enteros canónicos 0-65535, sin
/// repetir y nunca 31234 (el borrador es de *otro* kind).
/// Devuelve motivo si alguno está mal formado.
///
/// Draft `k` tags: canonical integers from 0 to 65535,
/// without repeats and never 31234 (the draft is of
/// *another* kind). Returns a rejection reason if any is
/// malformed, or if [requerido] and there is none.
String? _motivoTagsK(Evento evento, {required bool requerido}) {
  final ks = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'k') t,
  ];
  if (requerido && ks.isEmpty) {
    return 'invalid: borrador kind 31234 sin tag k con el kind '
        'del evento borrador (NIP-37)';
  }
  final vistos = <String>{};
  for (final k in ks) {
    if (k.length != 2 ||
        !_kindCanonico.hasMatch(k[1]) ||
        int.parse(k[1]) > 65535 ||
        k[1] == '31234') {
      return 'invalid: tag k "${k.length > 1 ? k[1] : ''}" no es '
          'un kind válido de borrador (NIP-37)';
    }
    if (!vistos.add(k[1])) {
      return 'invalid: tag k repetido en borrador (NIP-37)';
    }
  }
  return null;
}

/// null si no es borrador/checkpoint/lista privada o si está
/// bien formado; motivo de rechazo si no.
///
/// Validates the shape of a NIP-37 event. Returns `null` if
/// [evento] is not a draft, checkpoint, or private relay
/// list, or if it is well formed; otherwise returns the
/// rejection reason. Only the shape is checked -- the
/// NIP-44 payload is never decrypted, and who may publish
/// or read the event is enforced elsewhere (see the library
/// documentation above).
String? motivoBorradorInvalido(Evento evento) {
  String invalido(String detalle) => 'invalid: $detalle (NIP-37)';
  switch (evento.kind) {
    case 31234:
      final ds = [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == 'd') t,
      ];
      if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
        return invalido('borrador kind 31234 exige exactamente '
            'un tag d no vacío que lo identifique');
      }
      final motivoK = _motivoTagsK(evento, requerido: true);
      if (motivoK != null) return motivoK;
      // Vacío = borrador borrado; si no, payload NIP-44 v2.
      // Empty means the draft was deleted; otherwise the
      // content must be a NIP-44 v2 payload.
      if (evento.content.isNotEmpty && !esPayloadNip44Valido(evento.content)) {
        return invalido('borrador kind 31234 sin payload NIP-44 '
            'v2 válido (vacío solo para señalar borrado)');
      }
      return null;
    case 1234:
      final as = [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == 'a') t,
      ];
      if (as.length != 1 || as.single.length < 2 || as.single.length > 3) {
        return invalido('checkpoint kind 1234 exige exactamente '
            'un tag a a su borrador 31234');
      }
      final coordenada = as.single[1];
      final corte = coordenada.indexOf(':', 6);
      if (!coordenada.startsWith('31234:') ||
          corte < 0 ||
          !_hex64.hasMatch(coordenada.substring(6, corte)) ||
          coordenada.substring(corte + 1).isEmpty) {
        return invalido('tag a de checkpoint debe ser '
            '"31234:<pubkey>:<d>" del borrador padre');
      }
      if (coordenada.substring(6, corte) != evento.pubkey) {
        return invalido('checkpoint kind 1234 de borrador ajeno: '
            'la coordenada a debe ser del propio autor');
      }
      if (as.single.length == 3) {
        final hint = as.single[2];
        final uri = Uri.tryParse(hint);
        if (hint.isNotEmpty &&
            (uri == null ||
                (uri.scheme != 'ws' && uri.scheme != 'wss') ||
                uri.host.isEmpty)) {
          return invalido('hint de relay del tag a de checkpoint '
              'no es URL ws(s)');
        }
      }
      final motivoK = _motivoTagsK(evento, requerido: false);
      if (motivoK != null) return motivoK;
      if (!esPayloadNip44Valido(evento.content)) {
        return invalido('checkpoint kind 1234 sin payload '
            'NIP-44 v2 válido');
      }
      return null;
    case 10013:
      for (final t in evento.tags) {
        if (t.isEmpty) continue;
        if (!const {'-', 'nonce', 'expiration'}.contains(t[0])) {
          return invalido('kind 10013 sin tags públicos: la lista '
              'de relays privados va cifrada en content, un tag '
              '"${t[0]}" la filtraría');
        }
      }
      if (!esPayloadNip44Valido(evento.content)) {
        return invalido('kind 10013 sin payload NIP-44 v2 válido '
            'con los tags relay privados');
      }
      return null;
    default:
      return null;
  }
}
