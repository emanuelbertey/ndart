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
String? motivoDestinoPagoInvalido(Evento evento) {
  // Sin tag payto no hay nada que validar (el 10133 sin
  // payto es la lista vaciada): no escanear los tags de
  // cada EVENT (ver Evento.nombresTags).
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
