/// NIP-59, parte relay: gift wrap.
///
/// Capas: rumor (sin firmar, adentro) -> sello kind 13 (firmado
/// por el autor real, tags SIEMPRE vacíos, content NIP-44) ->
/// gift wrap kind 1059 (clave descartable, tag `p` al
/// destinatario, content NIP-44 del sello) o su variante
/// efímera kind 21059 (misma forma, el relay NO lo guarda:
/// semántica efímera 20000-29999 de NIP-01).
///
/// Lo que hace el relay acá:
/// - valida la forma: content con forma de payload NIP-44 v2
///   (sin descifrar: no tiene las claves), al menos un `p`
///   destinatario hex64 sin repetir con relay hint ws/wss
///   opcional; otros tags de ruteo (nonce PoW NIP-13,
///   expiration NIP-40) pasan.
/// - el sello 13 no se publica suelto: es capa interna y
///   difundirlo revelaría al autor real; solo viaja adentro
///   del wrap (como el token 27235 de NIP-98, no va por WS).
/// - sirve 1059 solo a su destinatario autenticado (NIP-42) en
///   REQ/COUNT/negentropy/difusión (portón SQL en
///   almacen_sqlite + evento_handler), y el 21059 efímero solo
///   en vivo a su destinatario autenticado: pedirlo sin auth
///   es auth-required y nunca queda guardado.
/// - borrado: el destinatario puede borrar con kind 5 (NIP-09)
///   el wrap que le p-taguea aunque lo firmó la clave
///   descartable, y la tumba impide que resucite (la spec lo
///   pide SHOULD; el vanish NIP-62 ya hacía lo mismo).
library;

import 'evento.dart';
import 'nip44.dart';

/// Kinds gift wrap que el relay rutea a un destinatario.
const kindsGiftWrap = {1059, 21059};

bool esGiftWrap(int kind) => kindsGiftWrap.contains(kind);

/// ¿El filtro pide explícitamente gift wrap? (sin kinds no
/// cuenta: un REQ amplio no se rechaza, el portón oculta).
bool pideGiftWrap(Iterable<int>? kinds) =>
    kinds != null && kinds.any(esGiftWrap);

/// Destinatarios `p` de un wrap (ya validados al entrar).
List<String> destinatariosGiftWrap(Evento evento) => [
      for (final t in evento.tags)
        if (t.length >= 2 && t[0] == 'p') t[1],
    ];

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// null si no es sello/wrap o si está bien formado; motivo si no.
String? motivoGiftWrapInvalido(Evento evento) {
  String invalido(String detalle) => 'invalid: $detalle (NIP-59)';
  if (evento.kind == 13) {
    if (evento.tags.isNotEmpty) {
      return invalido('sello kind 13 con tags: deben ir vacíos');
    }
    if (!esPayloadNip44Valido(evento.content)) {
      return invalido('sello kind 13 sin payload NIP-44 v2 válido');
    }
    return null;
  }
  if (!esGiftWrap(evento.kind)) return null;
  if (!esPayloadNip44Valido(evento.content)) {
    return invalido(
        'gift wrap kind ${evento.kind} sin payload NIP-44 v2 válido');
  }
  final destinatarios = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || tag[0] != 'p') continue;
    if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
      return invalido('tag p de gift wrap debe ser pubkey hex64 '
          'con relay hint opcional');
    }
    if (!destinatarios.add(tag[1])) {
      return invalido('destinatario p repetido en gift wrap');
    }
    if (tag.length == 3 && !_urlRelayValida(tag[2])) {
      return invalido('relay hint de p en gift wrap no es ws(s)');
    }
  }
  if (destinatarios.isEmpty) {
    return invalido('gift wrap kind ${evento.kind} sin tag p '
        'al destinatario');
  }
  return null;
}
