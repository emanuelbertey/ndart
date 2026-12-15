/// Cadena de validadores de forma, tercera parte: archivos,
/// imeta, video, foto, podcast, gift wrap, firma remota, DM legacy,
/// billetera, canales, calendario, en vivo y aserciones.
/// Primer motivo de rechazo o null.
///
/// Third part of the event-shape validator chain: files,
/// imeta tags, video, photos, podcasts, gift wraps,
/// remote signing, legacy direct messages, wallet
/// connect, public channels, calendar events, live
/// activities and trust assertions. It returns the first
/// rejection reason, or null when the event passes every
/// check in this part.
library;

import '../archivo.dart';
import '../aserciones.dart';
import '../billetera.dart';
import '../calendario.dart';
import '../canal.dart';
import '../en_vivo.dart';
import '../evento.dart';
import '../firma_remota.dart';
import '../foto.dart';
import '../gift_wrap.dart';
import '../imeta.dart';
import '../mensaje_directo.dart';
import '../podcast.dart';
import '../video.dart';

/// Primer motivo de rechazo de esta parte de la cadena, o
/// null si el evento pasa todos estos validadores.
///
/// First rejection reason from this part of the chain, or
/// null if [evento] passes every validator here.
///
/// The checks run in a fixed order and each one only
/// applies to its own kinds (or to its tag wherever it
/// appears), so an unrelated event passes through
/// untouched. Order matters where kinds or tags overlap:
/// NIP-94 file metadata (1063) first, then the NIP-92
/// `imeta` tag shape wherever it appears, so NIP-71
/// video (21/22/34235/34236) and NIP-68 photos (20) can
/// rely on each `imeta` already being well formed.
/// Next come NIP-F4 podcasts (10154/54/10064/10054),
/// NIP-59 seals and gift wraps (13/1059/21059; a loose
/// kind 13 seal is rejected here because publishing it
/// would reveal the real author), NIP-46 remote signing
/// (24133), NIP-04 legacy direct messages (4), NIP-47
/// wallet connect (13194/23194/23195/23196/23197),
/// NIP-28 public channels (40/41/42/43/44), NIP-52
/// calendar events (31922/31923/31924/31925) and NIP-53
/// live activities (30311/30312/30313/10312/1311).
/// NIP-85 trust assertions (30382-30385/10040) run last
/// in this part, before the generic NIP-73/NIP-24 checks
/// elsewhere in the chain, because the `k` tag of 30385
/// has no companion `i` tag and the `t` tag of 30382 is
/// a shared topic, not a hashtag. The detailed shape
/// rules live in each NIP's own validator; this function
/// only chains them.
String? motivoMultimediaInvalido(Evento evento) {
  // NIP-94: metadata de archivo kind 1063 bien formada
  // (url/m/x/ox obligatorios; size/dim/magnet/i/thumb/fallback).
  final motivoArchivo = motivoArchivoInvalido(evento);
  if (motivoArchivo != null) return motivoArchivo;
  // NIP-92: tag imeta bien formado donde aparezca (url + otro
  // campo, campos NIP-94 con su forma, un imeta por URL).
  final motivoImeta = motivoImetaInvalido(evento);
  if (motivoImeta != null) return motivoImeta;
  // NIP-71: video 21/22/34235/34236 bien formado (title, d en
  // direccionables, variante imeta de video o HLS, pista de
  // audio, text-track/segment/p/origin). Va después de NIP-92,
  // que ya validó la forma de cada imeta.
  final motivoVideo = motivoVideoInvalido(evento);
  if (motivoVideo != null) return motivoVideo;
  // NIP-68: foto kind 20 bien formada (title, imeta con m de
  // imagen aceptado, annotate-user, m/x sueltos espejo de los
  // imeta, p/location/g). Va después de NIP-92, que ya validó
  // la forma de cada imeta.
  final motivoFoto = motivoFotoInvalida(evento);
  if (motivoFoto != null) return motivoFoto;
  // NIP-F4: podcast 10154 (title/image/description, website,
  // autores p con rol), episodio 54 (title + audio con media
  // type opcional) y listas 10064 authored / 10054 favoritos
  // sin ítems repetidos. Cruzar autor 10154 contra su 10064
  // es del cliente, como pide la spec.
  final motivoPodcast = motivoPodcastInvalido(evento);
  if (motivoPodcast != null) return motivoPodcast;
  // NIP-59: sello 13 (tags vacíos) y gift wrap 1059/21059
  // (payload NIP-44 con forma válida + p destinatario) bien
  // formados. El sello es capa interna: publicarlo suelto
  // revelaría al autor real, así que no entra por WebSocket.
  final motivoGiftWrap = motivoGiftWrapInvalido(evento);
  if (motivoGiftWrap != null) return motivoGiftWrap;
  if (evento.kind == 13) {
    return 'invalid: sello kind 13 es capa interna del gift wrap, '
        'no se publica suelto (NIP-59)';
  }
  // NIP-46: firma remota kind 24133 bien formada (un solo p
  // destinatario distinto del autor, content NIP-44, sin tags
  // que filtren metadatos). Efímero: se difunde solo a su
  // destinatario autenticado (ver _difundir) y no se guarda.
  final motivoFirmaRemota = motivoFirmaRemotaInvalida(evento);
  if (motivoFirmaRemota != null) return motivoFirmaRemota;
  // NIP-04: mensaje directo legacy kind 4 bien formado (un
  // solo p destinatario, e anterior opcional, content
  // <base64>?iv=<base64> sin descifrar). Se guarda, pero solo
  // se sirve a autor/destinatario autenticados (ver _difundir
  // y el portón SQL), como pide el aviso de la spec.
  final motivoDm = motivoMensajeDirectoInvalido(evento);
  if (motivoDm != null) return motivoDm;
  // NIP-47: billetera (Wallet Connect) bien formada: info
  // 13194 público reemplazable; pedido 23194/respuesta
  // 23195/notificaciones 23196-23197 efímeros cifrados
  // (NIP-44 o NIP-04 legacy según tag encryption) con un
  // solo p destinatario. Se difunden solo a su destinatario
  // autenticado (ver _difundir) y no se guardan.
  final motivoBilletera = motivoBilleteraInvalida(evento);
  if (motivoBilletera != null) return motivoBilletera;
  // NIP-28: canal público 40/41/42/43/44 bien formado (JSON
  // name/about/picture, e root/reply, ocultar e, silenciar p).
  final motivoCanal = motivoCanalInvalido(evento);
  if (motivoCanal != null) return motivoCanal;
  // NIP-52: calendario 31922/31923/31924/31925 bien formado
  // (d+title, start/end, D en 31923, a al kind que va, status).
  final motivoCalendario = motivoCalendarioInvalido(evento);
  if (motivoCalendario != null) return motivoCalendario;
  // NIP-53: actividad en vivo 30311/30312/30313 (d, status,
  // starts/ends, conteos, relays, pinned, participantes p
  // con rol y prueba opcional), presencia 10312 y chat 1311
  // atados por tag a a la coordenada de la actividad.
  final motivoEnVivo = motivoEnVivoInvalido(evento);
  if (motivoEnVivo != null) return motivoEnVivo;
  // NIP-85: aserción de confianza 30382-30385 (d = sujeto,
  // resultados de la tabla por kind, k NIP-73 en 30385) y
  // proveedores 10040 (kind:tag + pubkey + relay, privado
  // cifrado NIP-44). Va antes de NIP-73/24: el k de 30385 no
  // tiene tag i compañero y el t de 30382 es tema común, no
  // hashtag.
  final motivoAsercion = motivoAsercionInvalida(evento);
  if (motivoAsercion != null) return motivoAsercion;
  return null;
}
