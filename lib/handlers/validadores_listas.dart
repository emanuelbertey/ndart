/// Cadena de validadores de forma, cuarta parte: listas,
/// identidades, ecash, órdenes P2P, borradores, datos de
/// app, torrents, comunidades, software, comandos slash,
/// perfil y tags
/// genéricos (emoji, aviso, alt, delegation, proxy, voz).
/// Primer motivo de rechazo o null.
///
/// Fourth part of the event-shape validator chain: lists,
/// external identities, ecash, P2P orders, drafts, app
/// data, torrents, communities, software, slash commands,
/// profile metadata and generic tags (emoji, content
/// warning, alt, delegation, proxy, voice). It returns
/// the first rejection reason, or null when the event
/// passes every check in this part.
library;

import '../archivos_http.dart';
import '../aviso_contenido.dart';
import '../blossom.dart';
import '../borrador.dart';
import '../cashu.dart';
import '../comando_slash.dart';
import '../comunidad.dart';
import '../contenido_externo.dart';
import '../datos_app.dart';
import '../delegacion.dart';
import '../emoji.dart';
import '../evento.dart';
import '../geocaching.dart';
import '../identidades_externas.dart';
import '../identificador_dns.dart';
import '../lista_relays.dart';
import '../listas.dart';
import '../monitoreo_relay.dart';
import '../mint_ecash.dart';
import '../nutzap.dart';
import '../orden_p2p.dart';
import '../perfil.dart';
import '../puenteado.dart';
import '../resumen_alternativo.dart';
import '../software.dart';
import '../torrent.dart';
import '../voz.dart';

/// Primer motivo de rechazo de esta parte de la cadena, o
/// null si el evento pasa todos estos validadores.
///
/// First rejection reason from this part of the chain, or
/// null if [evento] passes every validator here.
///
/// The checks run in a fixed order and each one only
/// applies to its own kinds (or to its tag wherever it
/// appears), so an unrelated event passes through
/// untouched. Order matters where kinds or tags overlap,
/// so that each event is rejected naming its own NIP:
/// NIP-B7 Blossom server list (10063) and NIP-96 HTTP
/// file-server list (10096) run before the generic
/// NIP-51 lists/sets, NIP-65 relay list (10002) and
/// NIP-66 relay discovery/monitor announcements
/// (30166/10166) come next, then NIP-CD slash commands
/// (31992/10992), NIP-CC geocaching, NIP-39 external
/// identities (10011), NIP-87 ecash mint announcements,
/// NIP-60 Cashu wallet, NIP-61 nutzaps, NIP-69 P2P
/// orders (38383, before NIP-73 because its `k` tag is
/// sell/buy, not a kind), NIP-37 drafts, NIP-78 app data
/// (30078), NIP-35 torrents, NIP-72 communities and
/// NIP-82 software, all before the generic checks:
/// NIP-73 external identifiers, NIP-05 DNS identifier,
/// NIP-24 profile metadata and generic `t`/`r` tags,
/// NIP-30 emoji tag, NIP-36 content-warning tag, NIP-31
/// alt tag, NIP-26 delegation tag, NIP-48 proxy tag and
/// NIP-A0 voice messages (1222/1244). The detailed shape
/// rules live in each NIP's own validator; this function
/// only chains them.
String? motivoListasInvalido(Evento evento) {
  // NIP-B7: lista Blossom 10063 (al menos un server http(s)
  // base, sin repetir ni disfrazado). Va antes de NIP-51,
  // que también conoce el 10063, para rechazar con su NIP.
  final motivoBlossom = motivoBlossomInvalido(evento);
  if (motivoBlossom != null) return motivoBlossom;
  // NIP-96: lista de servidores de archivos HTTP 10096
  // (al menos un server http(s) base, sin repetir ni
  // disfrazado). Deprecado a favor de B7; el relay guarda
  // la lista, no es servidor de archivos.
  final motivoArchivos = motivoArchivosHttpInvalido(evento);
  if (motivoArchivos != null) return motivoArchivos;
  // NIP-65: lista de relays 10002 (r ws(s) sin repetir,
  // marcador read/write opcional). Servir/validar siempre;
  // publicar la propia solo con auto_push (publicacion_relay).
  final motivoRelays = motivoListaRelaysInvalida(evento);
  if (motivoRelays != null) return motivoRelays;
  // NIP-66: descubrimiento 30166 (d URL/pubkey, rtt/n/T/N/R/
  // t/k/g) y anuncio de monitor 10166 (frequency/timeout/c/g).
  final motivoMonitoreo = motivoMonitoreoRelayInvalido(evento);
  if (motivoMonitoreo != null) return motivoMonitoreo;
  // NIP-51: lista/set bien formado (ítems por kind, d en sets,
  // privados cifrados; kind 10002 es NIP-65, validado arriba).
  final motivoLista = motivoListaInvalida(evento);
  if (motivoLista != null) return motivoLista;
  // NIP-CD: definición slash 31992 (command/title/description,
  // arg ordenados, alcances s) e instalados 10992 (a solo a
  // definiciones 31992). Va después de NIP-51, que ya validó
  // la forma de ítem de la lista. La invocación es texto
  // plano en cualquier evento: no se valida ni se ejecuta.
  final motivoSlash = motivoComandoSlashInvalido(evento);
  if (motivoSlash != null) return motivoSlash;
  // NIP-CC: geocaching 37516/7516/7517/37517 y log 1111
  // sobre tesoro (d/name/g prefijos/D/T/S, verificada con
  // 7517 embebido firmado y coherente, colección con a a
  // tesoros). Va antes de NIP-24: el r del tesoro es relay
  // ws(s), no URL web.
  final motivoGeocaching = motivoGeocachingInvalido(evento);
  if (motivoGeocaching != null) return motivoGeocaching;
  // NIP-39: identidades externas kind 10011 bien formadas
  // (tag i plataforma:identidad + prueba, forma por plataforma).
  final motivoIdentidades = motivoIdentidadesExternasInvalido(evento);
  if (motivoIdentidades != null) return motivoIdentidades;
  // NIP-87: anuncio de mint ecash 38172 Cashu / 38173
  // Fedimint y recomendación 38000 bien formados (d único,
  // u de conexión según tipo, nuts/modules, red n; en la
  // recomendación k 38172/38173 y a a esa coordenada).
  final motivoMint = motivoMintEcashInvalido(evento);
  if (motivoMint != null) return motivoMint;
  // NIP-60: billetera Cashu bien formada (17375/7375/7376/7374
  // con content NIP-44 a uno mismo; sin tags públicos que
  // filtren privkey/mint/proofs/historial, salvo e redeemed en
  // 7376 y mint+expiration en el quote 7374).
  final motivoCashu = motivoCashuInvalido(evento);
  if (motivoCashu != null) return motivoCashu;
  // NIP-61: nutzaps (info 10019 con relay/mint/pubkey P2PK
  // distinta de la identidad; nutzap 9321 con proofs P2PK
  // lockeados todos a la misma clave, u del mint, p único).
  final motivoNutzap = motivoNutzapInvalido(evento);
  if (motivoNutzap != null) return motivoNutzap;
  // NIP-69: orden P2P 38383 bien formada (obligatorios de la
  // spec, k sell/buy, f ISO 4217, s estado, amt/fa/pm/
  // premium, expires_at <= expiration, z order). Va antes de
  // NIP-73: el k de la orden es sell/buy, no un kind.
  final motivoOrden = motivoOrdenP2pInvalida(evento);
  if (motivoOrden != null) return motivoOrden;
  // NIP-37: borrador 31234 (d único, k requerido, content
  // NIP-44 o vacío=borrado), checkpoint 1234 (a al 31234
  // propio, content NIP-44) y relays privados 10013 (sin tags
  // públicos, content NIP-44). Antes de NIP-51: el 10013 no es
  // una lista pública.
  final motivoBorrador = motivoBorradorInvalido(evento);
  if (motivoBorrador != null) return motivoBorrador;
  // NIP-78: 30078 con un tag d no vacío (app/contexto).
  final motivoDatosApp = motivoDatosAppInvalido(evento);
  if (motivoDatosApp != null) return motivoDatosApp;
  // NIP-35: torrent 2003 (title + x info hash v1 + file con
  // tamaño, tracker/categoría t/referencia i de catálogo) y
  // comentario 2004 (e root/reply NIP-10) bien formados. Va
  // antes de NIP-73/24: el i de catálogo y la categoría t en
  // mayúscula (HD) de un torrent no son los de esas NIP.
  final motivoTorrent = motivoTorrentInvalido(evento);
  if (motivoTorrent != null) return motivoTorrent;
  // NIP-72: comunidad 34550 (d/name/description/image/rules,
  // moderadores p, relays) y aprobación 4550 (a de comunidad,
  // e/a del post, p autor, k, embebido que verifica y
  // coincide; cualquiera aprueba, el cliente decide).
  final motivoComunidad = motivoComunidadInvalida(evento);
  if (motivoComunidad != null) return motivoComunidad;
  // NIP-82: software bien formado (ficha 32267, release
  // 30063 con d=i@version, asset 3063 con MIME del Apéndice
  // C y exigencias Android/APK, set 30267 solo con a a
  // fichas, prueba de certificado 30509 y catálogo de
  // relays 10067). Va antes de NIP-73/24: el i de
  // release/asset es el id de la app y el r del catálogo
  // es ws(s), no los de esas NIP.
  final motivoSoftware = motivoSoftwareInvalido(evento);
  if (motivoSoftware != null) return motivoSoftware;
  // NIP-73: identificador externo i/I bien formado y con su
  // k/K de tipo (salvo fuente i de destacado 9802, NIP-84;
  // i de 10011/1063 es de NIP-39/94 y no se toca). Va después
  // de los específicos para que 22/25/84 rechacen con su NIP.
  final motivoExterno = motivoContenidoExternoInvalido(evento);
  if (motivoExterno != null) return motivoExterno;
  // NIP-05: identificador DNS nip05 de kind 0 bien formado
  // (<local-part>@<domain>, local-part solo a-z0-9-_.); que el
  // dominio lo respalde lo comprueba el cliente, el relay no
  // descarga el .well-known. Va antes de NIP-24 para que el
  // rechazo nombre su NIP.
  final motivoNip05 = motivoIdentificadorDnsInvalido(evento);
  if (motivoNip05 != null) return motivoNip05;
  // NIP-24: metadata kind 0 bien formada y tags genéricos
  // t (hashtag minúscula) / r (URL web) en cualquier kind.
  // Va después de los validadores específicos para que cada
  // NIP siga rechazando con su propio mensaje.
  final motivoPerfil = motivoPerfilInvalido(evento);
  if (motivoPerfil != null) return motivoPerfil;
  // NIP-30: tag emoji bien formado donde aparezca (kind
  // 0/1/1111/7/30315 de la spec, ítems 10030/30030 y demás
  // kinds que lo usan); va después de los específicos para
  // que 25/38/51 sigan rechazando con su propio mensaje.
  final motivoEmoji = motivoEmojiInvalido(evento);
  if (motivoEmoji != null) return motivoEmoji;
  // NIP-36: tag content-warning bien formado donde aparezca
  // (a lo sumo uno, motivo opcional no vacío). Va después de
  // foto/video para que 68/71 sigan rechazando con su mensaje.
  final motivoAviso = motivoAvisoContenidoInvalido(evento);
  if (motivoAviso != null) return motivoAviso;
  // NIP-31: tag alt bien formado donde aparezca (a lo sumo
  // uno, resumen no vacío; sin alt entra igual, es SHOULD del
  // cliente y la spec está unrecommended). Va después de
  // archivo/video/billetera para que 94/71/47 sigan
  // rechazando su alt con su propio mensaje.
  final motivoAlt = motivoResumenAlternativoInvalido(evento);
  if (motivoAlt != null) return motivoAlt;
  // NIP-26: tag delegation donde aparezca (token del
  // delegante sobre delegado+condiciones, kind/created_at
  // dentro de lo delegado; sin tag entra como siempre, la
  // spec está unrecommended pero una atribución falsa no se
  // guarda). Lo caro (Schnorr) solo si el tag viene.
  final motivoDelegacion = motivoDelegacionInvalida(evento);
  if (motivoDelegacion != null) return motivoDelegacion;
  // NIP-48: tag proxy de evento puenteado bien formado
  // donde aparezca (un solo origen, id según protocolo).
  final motivoPuenteado = motivoPuenteadoInvalido(evento);
  if (motivoPuenteado != null) return motivoPuenteado;
  // NIP-A0: mensaje de voz 1222 / respuesta 1244 bien formado
  // (content URL directa al audio, imeta de ese audio y, en
  // 1244, estructura NIP-22 raíz/padre). Va después de NIP-92,
  // que ya validó la forma de cada imeta.
  final motivoVoz = motivoVozInvalida(evento);
  if (motivoVoz != null) return motivoVoz;
  return null;
}
