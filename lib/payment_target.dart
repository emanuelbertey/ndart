/// NIP-A3, parte relay: destinos de pago `payto`. Un
/// kind 10133 (reemplazable por autor, reemplazo genérico
/// NIP-01) declara dónde cobrar en cualquier red o
/// plataforma con tags `["payto", "<tipo>", "<dirección>"]`:
/// tipo siempre en minúscula (`bitcoin`, `lightning`,
/// `bip352`, `cashme`, o uno desconocido, que el cliente
/// rinde como `payto://<tipo>/<dirección>` de RFC 8905) y
/// dirección tal cual la usa esa red (dirección on-chain,
/// lightning address, usuario, `$cashtag`, o con su
/// esquema propio, p. ej. `bitcoincash:<dirección>`).
///
/// La validación de red de cada tipo (checksum de una
/// dirección bitcoin, formato de un usuario de PayPal) es
/// del cliente, como dice la spec: el relay solo exige la
/// forma del tag, guarda y difunde, y sirve el 10133 por
/// autor+kind. El tag se valida donde aparezca, porque el
/// formato es el mismo en cualquier evento. Un 10133 sin
/// tags `payto` es la lista vaciada: reemplaza a la
/// anterior y retira los destinos, sin necesitar un
/// borrado kind 5. Mismo tipo con direcciones distintas
/// convive (dos billeteras bitcoin); el par exacto
/// repetido no aporta nada y se rechaza. Tags
/// desconocidos pasan.
///
/// NIP-A3, relay side: `payto` payment destinations. A
/// kind 10133 event (replaceable per author, generic
/// NIP-01 replacement) declares where to get paid on any
/// network or platform with `payto` tags of three
/// elements: the tag name, a type and an address. The
/// type is always lowercase (`bitcoin`, `lightning`,
/// `bip352`, `cashme`, or an unknown one, which the
/// client renders as an RFC 8905 `payto://` URI built
/// from the type and the address) and the address is
/// exactly as that network uses it (an on-chain address,
/// a lightning address, a username, a `$cashtag`, or one
/// carrying its own scheme, e.g. `bitcoincash:` followed
/// by the address).
///
/// Validating each type against its network (the
/// checksum of a bitcoin address, the shape of a PayPal
/// username) is the client's job, as the spec says: the
/// relay only requires the tag shape, stores and relays
/// the event, and serves the kind 10133 by author and
/// kind. The tag is validated wherever it appears,
/// because its format is the same in any event. A kind
/// 10133 without `payto` tags is the emptied list: it
/// replaces the previous one and withdraws the
/// destinations, with no need for a kind 5 deletion. The
/// same type with different addresses coexists (two
/// bitcoin wallets); an exactly repeated pair adds
/// nothing and is rejected. Unknown tags pass through.
library;

import 'evento.dart';

String _invalido(String detalle) => 'invalid: $detalle (NIP-A3)';

/// Tipo en minúscula: letra inicial y después letras,
/// dígitos o separadores simples (`bip352`, `bitcoincash`).
final _tipo = RegExp(r'^[a-z][a-z0-9]*([._-][a-z0-9]+)*$');
final _blancoOControl = RegExp(r'[\s\x00-\x1f\x7f]');

/// null si no hay tag `payto` o si todos están bien
/// formados. El kind 10133 sin `payto` vale (lista
/// vaciada); la forma se exige donde el tag aparezca.
///
/// Returns null when there is no `payto` tag or when
/// every `payto` tag is well formed; otherwise returns
/// the rejection reason. A kind 10133 without `payto`
/// tags is valid (the emptied list); the tag shape is
/// required wherever the tag appears.
String? invalidPaymentTargetReason(Evento evento) {
  // Sin tag payto no hay nada que validar (el 10133 sin
  // payto es la lista vaciada): no escanear los tags de
  // cada EVENT (ver Evento.nombresTags).
  // With no payto tag there is nothing to validate (a
  // kind 10133 without payto is the emptied list), so the
  // tags of every EVENT are not scanned.
  if (!evento.tieneTag('payto')) return null;
  final vistos = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || tag[0] != 'payto') continue;
    if (tag.length != 3) {
      return _invalido('tag payto debe ser '
          '["payto", <tipo>, <dirección>]');
    }
    if (!_tipo.hasMatch(tag[1])) {
      return _invalido('tipo payto debe ir en minúscula, '
          'sin espacios: ${tag[1]}');
    }
    final direccion = tag[2];
    if (direccion.isEmpty || direccion.contains(_blancoOControl)) {
      return _invalido('dirección payto vacía o con '
          'espacios/control: una dirección, usuario o '
          'handle va sin blancos');
    }
    if (!vistos.add('${tag[1]}\x00$direccion')) {
      return _invalido('destino payto repetido: '
          '${tag[1]} $direccion');
    }
  }
  return null;
}
