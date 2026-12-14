/// Cadena de validadores de forma, primera parte: chat C7,
/// clasificados, mercado, marcadores, foro, wiki, zaps y
/// artículos. Devuelve el primer motivo de rechazo o null,
/// en el mismo orden en que corría en evento_handler.
library;

import '../articulo.dart';
import '../chat_c7.dart';
import '../clasificado.dart';
import '../destacado.dart';
import '../destino_pago.dart';
import '../evento.dart';
import '../foro.dart';
import '../manejador_app.dart';
import '../marcador_web.dart';
import '../mensaje_publico.dart';
import '../mercado.dart';
import '../objetivo_zap.dart';
import '../sello_ots.dart';
import '../sitio_nsite.dart';
import '../wiki.dart';
import '../zap.dart';

/// Primer motivo de rechazo de esta parte de la cadena, o
/// null si el evento pasa todos estos validadores.
String? motivoContenidoInvalido(Evento evento) {
  // NIP-C7: kind 9 con contenido y tag q bien formado si responde.
  final motivoC7 = motivoChatC7Invalido(evento);
  if (motivoC7 != null) return motivoC7;
  // NIP-99: clasificado 30402 / borrador 30403 bien formado
  // (d+title+descripción, price/status/published_at/image/g).
  final motivoClasificado = motivoClasificadoInvalido(evento);
  if (motivoClasificado != null) return motivoClasificado;
  // NIP-15: mercado bien formado (puesto 30017, producto
  // 30018, vidriera 30019, subasta 30020, oferta 1021,
  // confirmación 1022; d = id del JSON, zonas/precios).
  final motivoMercado = motivoMercadoInvalido(evento);
  if (motivoMercado != null) return motivoMercado;
  // NIP-B0: marcador web 39701 bien formado (d = URI
  // canónica, https sin esquema; title/published_at/t).
  final motivoMarcador = motivoMarcadorWebInvalido(evento);
  if (motivoMarcador != null) return motivoMarcador;
  // NIP-A4: mensaje público kind 24 bien formado (texto,
  // destinatarios p sin repetir con hint ws(s), sin tag e:
  // no hay hilos; el ruteo inbox/outbox es del cliente).
  final motivoMensaje = motivoMensajePublicoInvalido(evento);
  if (motivoMensaje != null) return motivoMensaje;
  // NIP-A3: destino de pago payto bien formado donde
  // aparezca (tipo en minúscula, dirección sin blancos,
  // par sin repetir; kind 10133 reemplazable, sin payto
  // vacía la lista; validar la red es del cliente).
  final motivoDestinoPago = motivoDestinoPagoInvalido(evento);
  if (motivoDestinoPago != null) return motivoDestinoPago;
  // NIP-7D: hilo de foro kind 11 bien formado (texto y
  // title único de una línea si viene; sin title entra,
  // es SHOULD. Las respuestas son 1111 NIP-22 raíz K=11).
  final motivoForo = motivoForoInvalido(evento);
  if (motivoForo != null) return motivoForo;
  // NIP-03: atestación OpenTimestamps kind 1040 bien
  // formada (e/k únicos y .ots en base64 que parsea
  // entero, con digest = id sellado y al menos una
  // atestación de Bitcoin; verificarla contra la cadena
  // es del cliente).
  final motivoSello = motivoSelloOtsInvalido(evento);
  if (motivoSello != null) return motivoSello;
  // NIP-5A: manifiesto nsite raíz 15128 (sin d), nombrado
  // 35128 (d 1-13 [a-z0-9-]) y snapshot 5128 (a + x MUST)
  // bien formados: path absoluto->sha256 sin repetir ruta,
  // x aggregate recomputado, copia con a+A o ninguno,
  // server/title/description/source/app. El relay no hostea
  // el sitio ni descarga blobs: guarda y sirve manifiestos.
  final motivoNsite = motivoSitioNsiteInvalido(evento);
  if (motivoNsite != null) return motivoNsite;
  // NIP-54: wiki 30818 (d normalizado, title/summary, fork/
  // defer en a+e), merge 818 (a+p destino, e source) y
  // redirect 30819 (a a otro tema) bien formados.
  final motivoWiki = motivoWikiInvalido(evento);
  if (motivoWiki != null) return motivoWiki;
  // NIP-84: destacado 9802 bien formado (fuente e/a/i/r,
  // p author/editor/mention, context/comment; en quote
  // highlight menciones y fuente marcadas).
  final motivoDestacado = motivoDestacadoInvalido(evento);
  if (motivoDestacado != null) return motivoDestacado;
  // NIP-57: el zap request 9734 va directo al callback LNURL
  // del destinatario, nunca se publica en relays; el receipt
  // 9735 se valida entero (bolt11, description con el request
  // firmado y coherente, preimage) y el tag zap de splits
  // donde aparezca.
  if (evento.kind == kindZapRequest) {
    return 'invalid: zap request kind 9734 va al callback LNURL, '
        'no se publica en relays (NIP-57)';
  }
  final motivoZap = motivoZapInvalido(evento);
  if (motivoZap != null) return motivoZap;
  // NIP-75: objetivo de zap 9041 bien formado (amount/relays
  // obligatorios, closed_at/image/summary/r/a) y tag goal
  // donde aparezca; los beneficiarios van en tags zap (57).
  final motivoObjetivo = motivoObjetivoZapInvalido(evento);
  if (motivoObjetivo != null) return motivoObjetivo;
  // NIP-89: recomendación 31989 (d = kind recomendado, tags
  // a a fichas 31990 con hint/plataforma opcionales), ficha
  // 31990 (d, tags k, plantillas web/ios/android con
  // <bech32>, latest/next a manifiestos 35128, content
  // metadata o vacío) y tag client donde aparezca.
  final motivoManejador = motivoManejadorAppInvalido(evento);
  if (motivoManejador != null) return motivoManejador;
  // NIP-23: artículo 30023 / borrador 30024 bien formado.
  final motivoArticulo = motivoArticuloInvalido(evento);
  if (motivoArticulo != null) return motivoArticulo;
  return null;
}
