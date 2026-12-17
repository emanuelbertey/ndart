/// Límites propios del relay (seguridad/concurrencia): sin topes,
/// un solo cliente bloquea el isolate entero — medido con
/// banco/limites.py: un filtro de 5.000 autores tardó 2.596 ms en
/// armar el SQL, un evento de 200 KB entró y se guardó, y 30
/// suscripciones no tuvieron tope. Se declaran en NIP-11
/// (`limitation`) y se aplican antes del trabajo caro (parsear
/// JSON gigante, verificar Schnorr, consultar SQLite).
///
/// The relay's own limits (security/concurrency): without caps,
/// a single client blocks the whole isolate — measured with
/// banco/limites.py: a 5,000-author filter took 2,596 ms to
/// build the SQL, a 200 KB event got in and was stored, and 30
/// subscriptions had no cap. They are declared in NIP-11
/// (`limitation`) and applied before the expensive work
/// (parsing giant JSON, verifying Schnorr, querying SQLite).
library;

import 'dart:convert';

import 'hex.dart';

/// Tamaño máximo de un mensaje WS entrante, en caracteres
/// (≈ bytes: el UTF-8 nunca ocupa menos que los code units).
/// Ojo: este tope mira el mensaje ya ensamblado, así que el
/// transporte acota antes los bytes ensamblados a 3x este
/// valor y no negocia permessage-deflate (ver
/// conexion_ws.dart): con compresión, 65 KB en el cable
/// inflaban 64 MB antes del tope, y fragmentando sin FIN se
/// acumulaba sin límite.
///
/// Maximum size of an incoming WS message, in characters
/// (about bytes: UTF-8 never takes less than the code units).
/// Note: this cap looks at the already assembled message, so
/// the transport bounds the assembled bytes first at 3x this
/// value and does not negotiate permessage-deflate (see
/// conexion_ws.dart): with compression, 65 KB on the wire
/// inflated to 64 MB before the cap, and fragmenting without
/// FIN accumulated without limit.
const maxMensaje = 131072; // 128 KiB

/// Fragmentos WS por mensaje ensamblado. El tope de bytes no
/// alcanza: una continuación vacía suma 0 bytes pero queda
/// guardada como chunk en el ensamblador, así que sin tope de
/// conteo un cliente crudo acumulaba memoria sin límite sin
/// completar nunca el mensaje (y sin pasar por el rate limit
/// por mensaje) — medido con banco/bench_fragmentos_vacios.py:
/// 10 millones de continuaciones vacías subieron el RSS de
/// 294 a 828 MiB sin corte. 4.096 fragmentos para un mensaje
/// de 128 KiB es un promedio de 32 bytes por fragmento: ningún
/// cliente honesto fragmenta tan fino (los que fragmentan lo
/// hacen de a KiB). Al pasar el tope se cierra con 1008.
///
/// WS fragments per assembled message. The byte cap is not
/// enough: an empty continuation adds 0 bytes but is kept as a
/// chunk in the assembler, so with no count cap a raw client
/// piled up memory without limit without ever completing the
/// message (and without going through the per-message rate
/// limit) — measured with banco/bench_fragmentos_vacios.py:
/// 10 million empty continuations raised RSS from 294 to
/// 828 MiB with no cut. 4,096 fragments for a 128 KiB message
/// averages 32 bytes per fragment: no honest client fragments
/// that finely (those that fragment do it by KiB). Past the cap
/// the connection closes with 1008.
const maxFragmentosMensaje = 4096;

/// Profundidad máxima de anidamiento JSON de un mensaje
/// entrante. El tope de bytes no alcanza: en 128 KiB entran
/// ~60.000 niveles de `[[[[...]]]]` y `jsonDecode` los
/// materializa como 60.000 listas en el hilo principal —
/// medido con banco/bench_json_profundo.py: ~30 ms de decode
/// por mensaje profundo (50-70 ms de respuesta por WS), así
/// que al ritmo permitido de 20 mensajes/s una sola conexión
/// quema ~0,6 s de CPU por segundo y unas pocas saturan el
/// relay para los honestos. Ningún mensaje Nostr legítimo
/// pasa de ~4 niveles (EVENT con tags, REQ con filtros), así
/// que 64 sobra. El mismo tope vale para el JSON embebido en
/// el `content` o en un tag, que viaja como string y este
/// escaneo externo no ve: un kind 0 firmado con content de
/// 50.000 niveles pasaba y el validador de perfil lo
/// decodificaba entero en el hilo principal antes de
/// rechazarlo: ~19 ms de decode por evento contra 0,004 ms
/// del rechazo acotado, y en banco/bench_contenido_profundo.py
/// (200 kind 0 profundos, 4 conexiones en ráfaga) la mediana
/// hasta el último OK bajó de 5.476 a 2.828 ms y el REQ
/// honesto en plena inundación de 121 a 37 ms. Por eso todo
/// decode de JSON del cliente va por [jsonDecodeAcotado]. El
/// chequeo es un escaneo lineal que corta apenas se pasa el
/// tope: rechazar el ataque cuesta leer 65 caracteres, y
/// escanear un mensaje honesto típico
/// ~4 µs contra ~68 µs de su decode.
///
/// Maximum JSON nesting depth of an incoming message. The
/// byte cap is not enough: 128 KiB fits about 60,000 levels
/// of `[[[[...]]]]` and `jsonDecode` materializes them as
/// 60,000 lists on the main thread — measured with
/// banco/bench_json_profundo.py: about 30 ms of decode per
/// deep message (50-70 ms response over WS), so at the
/// allowed 20 messages/s a single connection burns about
/// 0.6 s of CPU per second and a few saturate the relay for
/// honest clients. No legitimate Nostr message goes past
/// about 4 levels (EVENT with tags, REQ with filters), so 64
/// is plenty. The same cap applies to JSON embedded in
/// `content` or in a tag, which travels as a string this
/// outer scan cannot see: a signed kind 0 with 50,000-level
/// content got through and the profile validator decoded it
/// whole on the main thread before rejecting it: about 19 ms
/// of decode per event against 0.004 ms for the bounded
/// rejection, and in banco/bench_contenido_profundo.py (200
/// deep kind 0 events, 4 bursting connections) the median to
/// the last OK dropped from 5,476 to 2,828 ms and an honest
/// REQ mid-flood from 121 to 37 ms. That is why every decode
/// of client JSON goes through [jsonDecodeAcotado]. The check
/// is a linear scan that stops as soon as the cap is passed:
/// rejecting the attack costs reading 65 characters, and
/// scanning a typical honest message about 4 µs against about
/// 68 µs for its decode.
const maxProfundidadJson = 64;

/// true si el JSON de [texto] anida más de
/// [maxProfundidadJson] niveles de `[`/`{` fuera de strings
/// (los corchetes dentro de un string, escapados o no, no
/// cuentan). No valida el JSON: eso sigue siendo
/// `jsonDecode`; esto solo acota su costo antes de llamarlo.
/// Corta en cuanto se pasa el tope, sin leer el resto.
///
/// true if the JSON in [texto] nests more than
/// [maxProfundidadJson] levels of `[`/`{` outside strings
/// (brackets inside a string, escaped or not, do not count).
/// It does not validate the JSON: that is still `jsonDecode`;
/// this only bounds its cost before calling it. Stops as soon
/// as the cap is passed, without reading the rest.
bool jsonDemasiadoProfundo(String texto) {
  var profundidad = 0;
  var enString = false;
  var escapado = false;
  for (var i = 0; i < texto.length; i++) {
    final c = texto.codeUnitAt(i);
    if (enString) {
      if (escapado) {
        escapado = false;
      } else if (c == 0x5C) {
        escapado = true;
      } else if (c == 0x22) {
        enString = false;
      }
    } else if (c == 0x22) {
      enString = true;
    } else if (c == 0x5B || c == 0x7B) {
      if (++profundidad > maxProfundidadJson) return true;
    } else if (c == 0x5D || c == 0x7D) {
      if (profundidad > 0) profundidad--;
    }
  }
  return false;
}

/// `jsonDecode` con el tope de [maxProfundidadJson] aplicado
/// antes: si [texto] anida más, lanza [FormatException] sin
/// decodificar, el mismo error que un JSON inválido, así los
/// validadores que ya capturan el decode rechazan con su
/// motivo de siempre. Es la única vía para decodificar JSON
/// que manda un cliente (content, tags, cuerpos HTTP): el
/// escaneo del mensaje externo no ve el JSON embebido en un
/// string (ver [maxProfundidadJson]).
///
/// `jsonDecode` with the [maxProfundidadJson] cap applied
/// first: if [texto] nests deeper, it throws [FormatException]
/// without decoding, the same error as invalid JSON, so
/// validators that already catch the decode reject with their
/// usual reason. It is the only way to decode JSON a client
/// sends (content, tags, HTTP bodies): the outer message scan
/// cannot see JSON embedded in a string (see
/// [maxProfundidadJson]).
dynamic jsonDecodeAcotado(String texto) {
  if (jsonDemasiadoProfundo(texto)) {
    throw const FormatException('JSON anidado demasiado profundo');
  }
  return jsonDecode(texto);
}

/// Adelanto máximo de `created_at` sobre el reloj del relay,
/// en segundos (NIP-11 `created_at_upper_limit`). Sin tope, una
/// nota fechada en el año 9999 queda primera en todo REQ
/// `created_at DESC` para siempre y con `limit` chico desplaza
/// a las honestas recientes, y un reemplazable/direccionable
/// futuro bloquea cualquier actualización posterior de ese
/// autor (el guardado pierde contra la fecha mayor) — medido
/// con banco/bench_futuro.py: 20 notas futuras ocuparon 20/20
/// de un REQ limit=20 con 20 honestas sembradas, y el perfil
/// kind 0 futuro dejó la actualización honesta en `duplicate`
/// sirviendo el perfil futuro. 900 s absorbe el reloj corrido
/// de un cliente honesto (la NIP-59 ya avisa que hay relays
/// que no sirven eventos futuros: los timestamps SHOULD ir en
/// el pasado) y se rechaza antes de hashear/verificar firma.
/// No hay tope inferior: sincronizar historia vieja y el
/// `created_at` aleatorizado hacia atrás del gift wrap son
/// legítimos.
///
/// How far `created_at` may run ahead of the relay clock, in
/// seconds (NIP-11 `created_at_upper_limit`). Without a cap, a
/// note dated in the year 9999 stays first in every REQ
/// `created_at DESC` forever and, with a small `limit`, pushes
/// out honest recent notes, and a future replaceable/addressable
/// event blocks any later update from that author (the store
/// loses against the larger date) — measured with
/// banco/bench_futuro.py: 20 future notes took 20/20 of a
/// REQ limit=20 with 20 honest ones seeded, and the future
/// kind 0 profile left the honest update as `duplicate` while
/// serving the future profile. 900 s absorbs an honest client's
/// skewed clock (NIP-59 already warns that some relays do not
/// serve future events: timestamps SHOULD be in the past) and
/// is rejected before hashing/verifying the signature. There is
/// no lower cap: syncing old history and the gift wrap's
/// backwards-randomized `created_at` are legitimate.
const maxAdelantoCreatedAtSegundos = 900;

/// Suscripciones vivas por conexión.
///
/// Live subscriptions per connection.
const maxSuscripciones = 20;

/// Pubkeys autenticadas (NIP-42) por conexión. El desafío no
/// vence y se reusa, así que sin tope una conexión autentica
/// claves nuevas a 20/s para siempre: medido con
/// banco/bench_auth_muchas.py, 40 claves distintas aceptadas en
/// una sola conexión en 99 ms. Cada pubkey queda en el conjunto
/// de la conexión y cada REQ/COUNT/NEG-OPEN lo ordena y lo une
/// como clave del cache de grupos ocultos y arma un
/// `IN (?, ...)` con 2 parámetros por pubkey en el portón de
/// privados (almacen_sqlite.dart): memoria y costo por pedido
/// crecían con la antigüedad de la conexión, sin techo. 16
/// sobra para un cliente multicuenta (lo normal es 1); pasarse
/// se rechaza antes de verificar la firma, y re-autenticar una
/// pubkey ya autenticada no consume cupo.
///
/// Authenticated pubkeys (NIP-42) per connection. The challenge
/// never expires and is reused, so without a cap one connection
/// authenticates new keys at 20/s forever: measured with
/// banco/bench_auth_muchas.py, 40 distinct keys accepted on a
/// single connection in 99 ms. Each pubkey stays in the
/// connection's set and every REQ/COUNT/NEG-OPEN sorts and joins
/// it as the hidden-groups cache key and builds an
/// `IN (?, ...)` with 2 parameters per pubkey in the private
/// gate (almacen_sqlite.dart): memory and per-request cost grew
/// with the connection's age, without a ceiling. 16 is plenty
/// for a multi-account client (the norm is 1); going over is
/// rejected before verifying the signature, and re-authenticating
/// an already authenticated pubkey consumes no quota.
const maxAutenticadosPorConexion = 16;

/// Tamaño máximo de un evento de autenticación (AUTH NIP-42
/// kind 22242 y token NIP-98 kind 27235): caracteres entre
/// `content` y todos los elementos de los tags, cantidad de
/// tags y de elementos en total. El legítimo trae content
/// vacío y 2-3 tags cortos (relay/challenge, u/method/payload),
/// pero sin tope propio valía el maxMensaje entero: medido con
/// banco/bench_auth_grande.py, 10 conexiones x 40 AUTH de
/// 110 KB con challenge correcto autenticaron todos y un REQ
/// honesto esperó 1.093 ms su EOSE (drenaje 1.907 ms), porque
/// cada uno pagaba serialize + SHA-256 de 110 KB en el hilo
/// principal (validateWithoutSignature) antes de mirar el challenge, y
/// es repetible 20 veces/s por conexión x100 por IP. El tope
/// se chequea antes de hashear y el escaneo corta apenas se
/// pasa (un tag con 40.000 elementos vacíos tampoco se recorre
/// entero); 8.192 caracteres sobra para una URL de relay larga
/// y deja el hash en ~10 µs.
///
/// Maximum size of an authentication event (AUTH NIP-42
/// kind 22242 and token NIP-98 kind 27235): characters across
/// `content` and every tag element, number of tags and total
/// number of elements. The legitimate one carries empty content
/// and 2-3 short tags (relay/challenge, u/method/payload), but
/// without its own cap the whole maxMensaje applied: measured
/// with banco/bench_auth_grande.py, 10 connections x 40 AUTH of
/// 110 KB with the right challenge all authenticated and an
/// honest REQ waited 1,093 ms for its EOSE (drain 1,907 ms),
/// because each one paid serializing + SHA-256 of 110 KB on the
/// main thread (validateWithoutSignature) before looking at the
/// challenge, repeatable 20 times/s per connection x100 per IP.
/// The cap is checked before hashing and the scan stops as soon
/// as it is exceeded (a tag with 40,000 empty elements is not
/// walked whole either); 8,192 characters is plenty for a long
/// relay URL and keeps the hash at about 10 µs.
const maxTamanoAuth = 8192;

/// Maximum tags in an authentication event.
const maxTagsAuth = 32;

/// Maximum total tag elements in an authentication event.
const maxElementosTagsAuth = 128;

/// true si un evento de autenticación supera [maxTamanoAuth] /
/// [maxTagsAuth] / [maxElementosTagsAuth] (ver arriba).
///
/// true if an authentication event exceeds [maxTamanoAuth] /
/// [maxTagsAuth] / [maxElementosTagsAuth] (see above).
bool authDemasiadoGrande(String contenido, List<List<String>> tags) {
  if (tags.length > maxTagsAuth || contenido.length > maxTamanoAuth) {
    return true;
  }
  var tamano = contenido.length;
  var elementos = 0;
  for (final t in tags) {
    for (final v in t) {
      if (++elementos > maxElementosTagsAuth) return true;
      tamano += v.length;
      if (tamano > maxTamanoAuth) return true;
    }
  }
  return false;
}

/// Conexiones WS vivas por IP y en total. El rate limit y el
/// tope de suscripciones son por conexión: sin este tope se
/// multiplican abriendo conexiones (medido con banco Python:
/// 250 conexiones de la misma IP aceptadas en 313 ms, o sea
/// 250 x 60 de ráfaga y 250 x 20 suscripciones que la difusión
/// recorre por cada evento). 100 por IP deja lugar a NAT y al
/// banco de difusión (41 conexiones); 1.000 en total acota
/// descriptores/memoria aunque vengan de muchas IP. Se rechaza
/// con HTTP 429 antes del upgrade WS.
///
/// Live WS connections per IP and in total. The rate limit and
/// the subscription cap are per connection: without this cap
/// they multiply by opening connections (measured with the
/// Python bench: 250 connections from the same IP accepted in
/// 313 ms, i.e. 250 x 60 burst and 250 x 20 subscriptions that
/// broadcast walks for every event). 100 per IP leaves room for
/// NAT and for the broadcast bench (41 connections); 1,000 in
/// total bounds descriptors/memory even across many IPs.
/// Rejected with HTTP 429 before the WS upgrade.
const maxConexionesPorIp = 100;

/// Maximum live WS connections in total.
const maxConexiones = 1000;

/// Ping WS periódico: una conexión muerta sin FIN (cliente que
/// desapareció, red cortada) retenía su cupo de conexiones y sus
/// suscripciones para siempre, y la difusión le seguía encolando
/// eventos en el buffer de salida — medido con banco Python: un
/// cliente crudo suscripto y mudo seguía conectado a los 8 s sin
/// recibir ni un ping, y nada lo iba a cortar nunca. Con ping
/// cada 30 s, dart:io cierra la que no responde pong en el
/// intervalo: el cupo se libera y la difusión deja de recorrer
/// sus suscripciones. Un cliente vivo responde pong a nivel
/// protocolo aunque la app esté ociosa (navegador, dart:io), así
/// que 30 s no echa a nadie honesto. Configurable por
/// RELAY_PING_SEGUNDOS para medirlo en el banco sin esperar 30 s.
///
/// Periodic WS ping: a dead connection without FIN (client that
/// vanished, network cut) kept its connection quota and its
/// subscriptions forever, and broadcast kept queueing events in
/// its output buffer — measured with the Python bench: a raw
/// subscribed, mute client was still connected at 8 s without
/// receiving a single ping, and nothing was ever going to cut
/// it. With a ping every 30 s, dart:io closes the one that does
/// not answer pong within the interval: the quota is freed and
/// broadcast stops walking its subscriptions. A live client
/// answers pong at protocol level even if the app is idle
/// (browser, dart:io), so 30 s kicks out no honest client.
/// Configurable via RELAY_PING_SEGUNDOS to measure it in the
/// bench without waiting 30 s.
const intervaloPingWs = Duration(seconds: 30);

/// Rate limit de frames de control WS entrantes (ping/pong)
/// por conexión. El rate limit de mensajes es de Sesion y solo
/// mira mensajes de texto completos: los frames de control se
/// atienden en conexion_ws.dart sin pasar por ahí, y cada ping
/// se responde con un pong escrito directo al socket, fuera
/// de la cola de salida acotada. Medido con
/// banco/bench_ping_ws.py: una sola conexión mandó 200.000
/// pings en pipeline y recibió 200.000 pongs en 3,41 s
/// (58.670/s) sin ningún corte — parseo frame a frame y una
/// escritura por pong en el hilo principal, contra los
/// 20 mensajes/s que se le permiten a un cliente de texto; y
/// si el inundador no lee los pongs, estos se acumulan en el
/// buffer del socket sin el tope de cola_salida.dart. Un
/// cliente honesto manda ping cada varios segundos como
/// mucho (keepalive) y pong solo en respuesta al ping del
/// relay (cada [intervaloPingWs]): ráfaga 20 + 10/s sobra, y
/// pasarse cierra con 1008 en vez de descartar en silencio,
/// porque seguir parseando los frames del inundador ya es el
/// costo que se quiere cortar.
///
/// Rate limit of incoming WS control frames (ping/pong) per
/// connection. The message rate limit belongs to Sesion and only
/// looks at complete text messages: control frames are handled
/// in conexion_ws.dart without going through it, and each ping
/// is answered with a pong written straight to the socket,
/// outside the bounded output queue. Measured with
/// banco/bench_ping_ws.py: a single connection sent 200,000
/// pipelined pings and received 200,000 pongs in 3.41 s
/// (58,670/s) with no cut at all — frame-by-frame parsing and
/// one write per pong on the main thread, against the
/// 20 messages/s a text client is allowed; and if the flooder
/// does not read the pongs, they pile up in the socket buffer
/// without cola_salida.dart's cap. An honest client sends ping
/// every few seconds at most (keepalive) and pong only in reply
/// to the relay's ping (every [intervaloPingWs]): burst 20 +
/// 10/s is plenty, and going over closes with 1008 instead of
/// silently dropping, because continuing to parse the flooder's
/// frames is exactly the cost to cut.
const rafagaControlWs = 20;

/// Sustained WS control frames per second per connection.
const controlWsPorSegundo = 10;

/// Idle HTTP máximo antes de cortar la conexión (slowloris): el
/// tope de conexiones es solo WS, tras el upgrade, así que una
/// conexión TCP que manda media cabecera HTTP y se calla nunca
/// llega al handler, no cuenta para ningún tope y retiene un
/// descriptor — medido con banco/bench_slowloris_http.py: 300
/// sockets a medio abrir en ~1 s, los 300 seguían abiertos a los
/// 8 s. dart:io los corta solo por `HttpServer.idleTimeout`
/// (defecto 120 s, y la conexión marcada idle cae recién en el
/// segundo tick: hasta 240 s de vida; gotear bytes no limpia la
/// marca, solo completar un pedido). Sin tope de cantidad en la
/// API de HttpServer, acortar el idle es lo que acota la ventana:
/// con 15 s el slowloris cae a los 15-30 s. El keep-alive honesto
/// (GET NIP-11, RPC NIP-86) reusa en segundos o reconecta; el WS
/// ya upgradeado es un socket detached y no lo toca este timeout
/// (su vida la manda el ping). Configurable por
/// RELAY_HTTP_IDLE_SEGUNDOS para medirlo en el banco.
///
/// Maximum HTTP idle before cutting the connection (slowloris):
/// the connection cap is WS-only, after the upgrade, so a TCP
/// connection that sends half an HTTP header and goes quiet
/// never reaches the handler, counts towards no cap and holds a
/// descriptor — measured with banco/bench_slowloris_http.py:
/// 300 half-open sockets in about 1 s, all 300 still open at
/// 8 s. dart:io only cuts them via `HttpServer.idleTimeout`
/// (default 120 s, and the idle-marked connection drops only on
/// the second tick: up to 240 s of life; dripping bytes does not
/// clear the mark, only completing a request does). With no
/// count cap in the HttpServer API, shortening the idle is what
/// bounds the window: at 15 s the slowloris drops at 15-30 s.
/// Honest keep-alive (NIP-11 GET, NIP-86 RPC) reuses within
/// seconds or reconnects; the upgraded WS is a detached socket
/// and this timeout does not touch it (its life is ruled by the
/// ping). Configurable via RELAY_HTTP_IDLE_SEGUNDOS to measure
/// it in the bench.
const intervaloIdleHttp = Duration(seconds: 15);

/// Eco máximo de texto del cliente en una respuesta de rechazo.
/// Sin acotar, un id/subId/tipo/clave de filtro de ~100 KB (entra
/// en maxMensaje) volvía entero en el OK/CLOSED/NOTICE/NEG-ERR:
/// medido con banco/bench_eco.py, cada rechazo devolvía ~100 KB
/// y una ráfaga de 50 dentro del rate limit, 5 MB de salida con
/// texto que elige el cliente, sin guardar nada. Un id válido
/// tiene 64 y un subId válido como mucho 64, así que truncar el
/// eco a 64 no toca a ningún cliente honesto; el motivo de un
/// rechazo se acota a 512 en Sesion.enviar como red de seguridad
/// (hay validadores que citan el valor de un tag en el motivo).
///
/// Maximum echo of client text in a rejection reply. Unbounded,
/// an id/subId/type/filter key of about 100 KB (it fits in
/// maxMensaje) came back whole in the OK/CLOSED/NOTICE/NEG-ERR:
/// measured with banco/bench_eco.py, each rejection returned
/// about 100 KB and a burst of 50 within the rate limit, 5 MB
/// of output with text the client chooses, storing nothing. A
/// valid id is 64 long and a valid subId at most 64, so
/// truncating the echo to 64 touches no honest client; a
/// rejection reason is bounded to 512 in Sesion.enviar as a
/// safety net (some validators quote a tag value in the reason).
const maxEcoId = 64;

/// Maximum echo of a rejection reason / control text.
const maxEcoControl = 512;

/// [valor] truncado a [maximo] runas para devolverlo en eco.
/// Por runas y no por code units: cortar un par surrogate al
/// medio dejaría un surrogate suelto en el JSON de salida.
///
/// [valor] truncated to [maximo] runes to echo it back. By
/// runes and not code units: cutting a surrogate pair in half
/// would leave a lone surrogate in the output JSON.
String ecoAcotado(String valor, [int maximo = maxEcoId]) =>
    valor.length <= maximo
        ? valor
        : String.fromCharCodes(valor.runes.take(maximo));

/// Filtros por mensaje REQ.
///
/// Filters per REQ message.
const maxFiltros = 10;

/// Valores totales por filtro (ids + authors + kinds + tags `#x`):
/// cada valor es un parámetro SQL y una condición OR.
///
/// Total values per filter (ids + authors + kinds + `#x` tags):
/// each value is a SQL parameter and an OR condition.
const maxValoresFiltro = 1000;

/// Filas máximas por filtro en un REQ, pida lo que pida el cliente
/// (sin `limit` también: devolver 30.000 filas costaba ~187 ms).
///
/// Maximum rows per filter in a REQ, whatever the client asks
/// (without `limit` too: returning 30,000 rows cost about
/// 187 ms).
const maxLimit = 1000;

/// Tags por evento: cada tag de una letra se indexa en event_tags.
///
/// Tags per event: each one-letter tag is indexed in event_tags.
const maxTags = 2000;

/// Cola máxima de verificaciones Schnorr esperando un isolate
/// libre (pool_verificacion.dart). La firma se verifica en
/// paralelo fuera del hilo principal; sin tope, una inundación
/// que pasa el rate limit por conexión (muchas conexiones)
/// acumularía trabajo y memoria sin límite y la latencia de
/// todos crecería con la cola. Con la cola llena el EVENT se
/// rechaza al instante con `rate-limited` (backpressure), sin
/// verificar ni guardar. 512 trabajos son <1 s de espera con
/// el pool saturado y sobra para la ráfaga del banco (200).
/// Configurable por RELAY_COLA_VERIFICACION.
///
/// Maximum queue of Schnorr verifications waiting for a free
/// isolate (pool_verificacion.dart). Signatures are verified in
/// parallel off the main thread; without a cap, a flood that
/// passes the per-connection rate limit (many connections)
/// would pile up work and memory without limit and everyone's
/// latency would grow with the queue. With the queue full the
/// EVENT is rejected at once with `rate-limited` (backpressure),
/// without verifying or storing. 512 jobs are under 1 s of wait
/// with the pool saturated and plenty for the bench burst (200).
/// Configurable via RELAY_COLA_VERIFICACION.
const maxColaVerificacion = 512;

/// Trabajos máximos en la cadena de procesamiento de EVENT de
/// la sesión (Sesion.encadenarEvento), entre esperando y en
/// curso. La vía normal ya entra acotada por el pool
/// (maxColaVerificacion), pero el duplicado exacto ya guardado
/// saltea el pool — su firma ya verificó al entrar — y entraba
/// directo a la cadena sin tope: inundar duplicados caros
/// (1.500 tags, 67 KB) desde 20 conexiones al ritmo que el
/// rate limit deja pasar dejaba un atraso de 4.031 eventos y
/// el OK honesto a 19,5 s (banco/bench_duplicado_cadena.py);
/// el atraso — trabajo y eventos retenidos en memoria —
/// crecía sin techo mientras durara la inundación. Con el
/// tope, el exceso se rechaza al instante con
/// `rate-limited` (el duplicado ya está guardado: reintentar
/// después responde `duplicate`), y solo puede ocupar la
/// mitad de la cadena: la otra mitad queda reservada a
/// eventos nuevos. 1.024 queda por encima de la cola del pool
/// (512 + trabajadores), así la vía normal no lo toca salvo
/// que se configure una cola de verificación mayor.
///
/// Maximum jobs in the session's EVENT processing chain
/// (Sesion.encadenarEvento), waiting plus in flight. The normal
/// path already enters bounded by the pool
/// (maxColaVerificacion), but an exact duplicate already stored
/// skips the pool — its signature already verified on entry —
/// and entered the chain directly with no cap: flooding expensive
/// duplicates (1,500 tags, 67 KB) from 20 connections at the pace
/// the rate limit lets through left a backlog of 4,031 events
/// and the honest OK at 19.5 s (banco/bench_duplicado_cadena.py);
/// the backlog — work and events held in memory — grew without a
/// ceiling while the flood lasted. With the cap, the excess is
/// rejected at once with `rate-limited` (the duplicate is already
/// stored: retrying later answers `duplicate`), and it may only
/// occupy half the chain: the other half stays reserved for new
/// events. 1,024 sits above the pool queue (512 + workers), so
/// the normal path never touches it unless a larger verification
/// queue is configured.
const maxCadenaEventos = 1024;

/// Cola de salida máxima por conexión, en bytes encolados sin
/// entregar al socket (cola_salida.dart). Sin tope, un cliente
/// que se suscribe y deja de leer acumulaba todo lo difundido en
/// el buffer de dart:io: medido con
/// banco/bench_consumidor_lento.py, 150 eventos efímeros de
/// 90 KB difundidos x20 suscripciones al lento (257 MB) subieron
/// el RSS del relay de 278 a 556 MB, y eventos efímeros ni
/// siquiera se guardan — el crecimiento no tenía techo. Con la
/// cola acotada, al superar el tope se descarta lo encolado y se
/// corta esa conexión (política de consumidor lento); un REQ
/// grande de un cliente que sí lee no se corta: el handler
/// manda por tandas esperando drenaje. Se cuentan bytes UTF-8
/// reales (la cola encola bytes, cola_salida.dart), no caracteres: con
/// String.length el contenido CJK acumulaba ~3x el tope antes
/// del corte (banco/bench_cola_utf8.py). 16 MiB sobra para una
/// ráfaga de difusión (un evento máximo x20 subs = 2,5 MiB) y
/// acota cada conexión lenta a ~16 MiB + el buffer interno del
/// socket (~2,6 MB medidos). Es el default de [cache]
/// output_queue_mb en relay.toml (config_relay.dart);
/// RELAY_COLA_SALIDA_BYTES lo pisa explícito si se configura.
///
/// Maximum output queue per connection, in bytes queued without
/// delivery to the socket (cola_salida.dart). Without a cap, a
/// client that subscribes and stops reading piled up everything
/// broadcast in dart:io's buffer: measured with
/// banco/bench_consumidor_lento.py, 150 ephemeral 90 KB events
/// broadcast x20 subscriptions to the slow one (257 MB) raised
/// the relay RSS from 278 to 556 MB, and ephemeral events are
/// not even stored — the growth had no ceiling. With the queue
/// bounded, exceeding the cap discards what is queued and cuts
/// that connection (slow-consumer policy); a large REQ from a
/// client that does read is not cut: the handler sends in
/// batches waiting for drain. Real UTF-8 bytes are counted (the
/// queue enqueues bytes, cola_salida.dart), not characters: with
/// String.length, CJK content piled up about 3x the cap before
/// the cut (banco/bench_cola_utf8.py). 16 MiB is plenty for a
/// broadcast burst (a maximum event x20 subs = 2.5 MiB) and
/// bounds each slow connection to about 16 MiB + the socket's
/// internal buffer (about 2.6 MB measured). It is the default of
/// the `[cache]` output_queue_mb in relay.toml
/// (config_relay.dart); RELAY_COLA_SALIDA_BYTES overrides it
/// explicitly if configured.
const maxColaSalidaBytes = 16 * 1024 * 1024;

/// Claims de invitación NIP-43 pendientes (sin usar) en total.
/// Pedir kind 28935 por REQ acuña un claim: sin tope, medido con
/// banco/bench_invitaciones.py, 20 conexiones anónimas acuñaron
/// 500 claims distintos en 0,83 s (600 firmas Schnorr/s en el
/// hilo principal, un REQ honesto a 23,4 ms de mediana) y cada
/// claim queda como fila permanente en SQLite hasta que alguien
/// lo usa en un join 28934: la tabla crecía sin techo y la
/// invitación no invitaba a nadie en particular. Ahora cada
/// conexión tiene a lo sumo una invitación viva (repetir el REQ
/// reusa el mismo evento firmado, sin fila ni firma nuevas) y
/// el total pendiente se acota acá: rotando conexiones se llega
/// al techo y se deja de acuñar (el admin sigue creando claims
/// por NIP-86 createclaim, que no pasa por este tope).
/// Configurable por RELAY_MAX_CLAIMS_PENDIENTES.
///
/// Pending (unused) NIP-43 invite claims in total. Asking for
/// kind 28935 by REQ mints a claim: without a cap, measured with
/// banco/bench_invitaciones.py, 20 anonymous connections minted
/// 500 distinct claims in 0.83 s (600 Schnorr signatures/s on
/// the main thread, an honest REQ at 23.4 ms median) and each
/// claim stays as a permanent SQLite row until someone uses it
/// in a 28934 join: the table grew without a ceiling and the
/// invite invited nobody in particular. Now each connection has
/// at most one live invite (repeating the REQ reuses the same
/// signed event, no new row or signature) and the pending total
/// is bounded here: rotating connections hits the ceiling and
/// minting stops (the admin still creates claims via NIP-86
/// createclaim, which does not go through this cap).
/// Configurable via RELAY_MAX_CLAIMS_PENDIENTES.
const maxClaimsPendientes = 1000;

/// Registros Negentropy (NIP-77) retenidos en total por
/// conexión, sumando todas sus sesiones vivas. El tope por
/// reconciliación (50.000, neg_handler.dart) y el de sesiones
/// por conexión (maxSuscripciones) no acotaban el producto:
/// medido con banco/bench_neg_sesiones.py sembrando 50.000
/// kind 1, una conexión abrió 20 NEG-OPEN con el mismo filtro
/// amplio y el RSS subió de 304 a 413 MiB (+109 MiB por
/// 1.000.000 de registros retenidos: objeto + Uint8List de 32
/// bytes por registro), y una segunda conexión otros +115 MiB
/// — amplificación del lado del servidor, porque cada sesión
/// copia el set entero de la base, no bytes que mande el
/// cliente. 50.000 en total deja intacta la sincronización
/// legítima máxima de una sesión y permite varias sesiones
/// chicas que sumen eso; reemplazar una sesión libera sus
/// registros antes de contar. Configurable por
/// RELAY_MAX_REGISTROS_NEG.
///
/// Negentropy (NIP-77) records retained in total per connection,
/// summing all its live sessions. The per-reconciliation cap
/// (50,000, neg_handler.dart) and the sessions-per-connection cap
/// (maxSuscripciones) did not bound the product: measured with
/// banco/bench_neg_sesiones.py seeding 50,000 kind 1, one
/// connection opened 20 NEG-OPEN with the same broad filter and
/// RSS rose from 304 to 413 MiB (+109 MiB for 1,000,000 retained
/// records: object + 32-byte Uint8List per record), and a second
/// connection another +115 MiB — server-side amplification,
/// because each session copies the whole set from the database,
/// not bytes the client sends. 50,000 in total leaves the largest
/// legitimate sync of one session intact and allows several small
/// sessions adding up to that; replacing a session frees its
/// records before counting. Configurable via
/// RELAY_MAX_REGISTROS_NEG.
const maxRegistrosNegPorConexion = 50000;

/// Expirados (NIP-40) que una consulta purga de SQLite como
/// máximo. Antes cada REQ/COUNT/NEG purgaba TODOS los vencidos
/// sincrónico en el hilo principal: con 20.000 eventos con el
/// mismo `expiration` (publicables a 20/s por conexión entre
/// muchas, o un cliente que programa el vencimiento en masa)
/// el primer REQ tras el vencimiento bloqueaba 1,45-2,37 s a
/// todos los demás (banco/bench_purga_masiva.dart: borrar
/// cobra ~90 µs/evento entre índices, tags y trigger FTS).
/// Ahora la condición de expiración va en el WHERE de cada
/// consulta (consulta_sql.dart), así que lo vencido no se
/// sirve aunque siga en la base, y la purga física avanza de
/// a esta tanda por consulta (primera consulta tras el
/// vencimiento masivo: mediana 26,2 ms contra los 2.370 de
/// antes, y ~6 ms por tanda siguiente; mismo banco) hasta
/// vaciar.
/// Al abrir la base se sigue purgando todo (todavía no hay
/// clientes que bloquear).
///
/// Expired events (NIP-40) one query physically purges from
/// SQLite at most. Queries filter expiration in SQL, so an
/// expired event is never served while it waits for its
/// batch; opening the database still purges everything.
const tandaPurgaExpirados = 100;

/// Rate limit por conexión (cubeta de tokens): ráfaga inicial y
/// recarga sostenida de mensajes/s. Sin tope, medido con banco
/// Python: una conexión mandó 300 EVENT en 0,97 s (309
/// verificaciones Schnorr/s en el isolate único) y un usuario
/// normal esperó 926 ms su OK detrás de la inundación. 60 de
/// ráfaga + 20/s sobra para un cliente humano (el benchmark de
/// 10 usuarios manda ~20 mensajes por conexión) y corta el
/// abuso antes de parsear JSON o verificar firma.
///
/// Per-connection rate limit (token bucket): initial burst and
/// sustained refill of messages/s. Without a cap, measured with
/// the Python bench: one connection sent 300 EVENT in 0.97 s
/// (309 Schnorr verifications/s on the single isolate) and a
/// normal user waited 926 ms for their OK behind the flood. A
/// burst of 60 + 20/s is plenty for a human client (the
/// 10-user benchmark sends about 20 messages per connection)
/// and cuts abuse before parsing JSON or verifying signatures.
const rafagaMensajes = 60;

/// Sustained messages per second per connection.
const mensajesPorSegundo = 20;

/// Rate limit HTTP por IP (info NIP-11 y RPC NIP-86, no el
/// upgrade WS: ese ya tiene tope de conexiones por IP y un
/// cliente honesto puede reconectar en ráfaga). El rate limit
/// de mensajes es por conexión WS, así que el HTTP quedaba sin
/// tope y compite por el mismo hilo principal: medido con
/// banco/bench_nip11_http.py, 8 conexiones keep-alive hacían
/// 4.084 GET/s de la info y un REQ honesto pasaba de 0,36 a
/// 2,35 ms de mediana; con banco/bench_rpc_firma.py, POST RPC
/// sin auth válido forzaban 276 verificaciones Schnorr/s en el
/// pool y el REQ honesto de 0,7 a 4,5 ms. Un cliente honesto
/// pide la info una vez por sesión y el RPC es de admin: ráfaga
/// 60 + 20/s por IP sobra incluso tras NAT, y lo que sobra se
/// rechaza 429 antes de leer cuerpo, hashear o codificar JSON.
///
/// HTTP rate limit per IP (NIP-11 info and NIP-86 RPC, not the
/// WS upgrade: that already has a per-IP connection cap and an
/// honest client may reconnect in a burst). The message rate
/// limit is per WS connection, so HTTP was left uncapped and
/// competes for the same main thread: measured with
/// banco/bench_nip11_http.py, 8 keep-alive connections made
/// 4,084 GET/s of the info and an honest REQ went from 0.36 to
/// 2.35 ms median; with banco/bench_rpc_firma.py, RPC POSTs
/// without valid auth forced 276 Schnorr verifications/s in the
/// pool and the honest REQ from 0.7 to 4.5 ms. An honest client
/// asks for the info once per session and RPC is admin-only:
/// burst 60 + 20/s per IP is plenty even behind NAT, and the
/// excess is rejected 429 before reading the body, hashing or
/// encoding JSON.
const rafagaHttpPorIp = 60;

/// Sustained HTTP requests per second per IP.
const httpPorIpPorSegundo = 20;

/// Rate limit de upgrades WS por IP y en total. El tope de
/// conexiones es de concurrentes, no de ritmo, y el upgrade no
/// pasa por el rate limit HTTP: conectar, esperar el 101 y
/// cerrar libera el cupo al instante, así que una sola IP
/// forzaba handshakes sin techo (parseo HTTP + SHA-1 del
/// accept + registro de sesión + bomba de salida + timer de
/// ping por conexión) en el hilo principal — medido con
/// banco/bench_churn_ws.py: 2.036 handshakes/s de una IP y un
/// REQ honesto de 0,35 a 2,43 ms de mediana. La ráfaga por IP
/// (120) supera el cupo concurrente por IP (100): llenar el
/// cupo de una vez sigue andando, y sobran 20 para
/// reconexiones; el sostenido de 20/s sobra para reconectar
/// tras una caída incluso tras NAT. La cubeta global acota el
/// mismo churn rotando IPs (en IPv6 un /64 da millones, cada
/// una con su ráfaga): ráfaga 1.000 = el cupo total de
/// conexiones, así una reconexión masiva tras reiniciar el
/// relay entra de una, y 100/s sostenidos acotan el trabajo
/// de handshake del hilo principal venga de donde venga. Se
/// rechaza con HTTP 429 antes de reservar cupo ni upgrade.
/// Configurable por RELAY_RAFAGA_UPGRADE /
/// RELAY_UPGRADES_POR_SEGUNDO (solo la cubeta por IP).
///
/// Rate limit of WS upgrades per IP and in total. The connection
/// cap is about concurrent ones, not pace, and the upgrade does
/// not go through the HTTP rate limit: connecting, waiting for
/// the 101 and closing frees the quota at once, so a single IP
/// forced handshakes without a ceiling (HTTP parsing + SHA-1 of
/// the accept + session registration + output pump + ping timer
/// per connection) on the main thread — measured with
/// banco/bench_churn_ws.py: 2,036 handshakes/s from one IP and
/// an honest REQ from 0.35 to 2.43 ms median. The per-IP burst
/// (120) exceeds the per-IP concurrent quota (100): filling the
/// quota at once still works, with 20 to spare for reconnects;
/// the sustained 20/s is plenty to reconnect after an outage
/// even behind NAT. The global bucket bounds the same churn
/// rotating IPs (in IPv6 a /64 gives millions, each with its own
/// burst): burst 1,000 = the total connection quota, so a mass
/// reconnect after restarting the relay gets in at once, and a
/// sustained 100/s bounds the main thread's handshake work
/// wherever it comes from. Rejected with HTTP 429 before
/// reserving quota or upgrading. Configurable via
/// RELAY_RAFAGA_UPGRADE / RELAY_UPGRADES_POR_SEGUNDO (only the
/// per-IP bucket).
const rafagaUpgradePorIp = 120;

/// Sustained WS upgrades per second per IP.
const upgradesPorIpPorSegundo = 20;

/// Global WS upgrade burst.
const rafagaUpgradeTotal = 1000;

/// Sustained WS upgrades per second in total.
const upgradesTotalesPorSegundo = 100;

/// Cubeta de tokens con reloj inyectable para testearla sin
/// esperar tiempo real.
///
/// Token bucket with an injectable clock so it can be tested
/// without waiting for real time.
class CubetaTokens {
  /// Creates a bucket with [rafaga] burst tokens refilling at
  /// [porSegundo] per second; [ahoraMs] injects the clock.
  CubetaTokens(
      {this.rafaga = rafagaMensajes,
      this.porSegundo = mensajesPorSegundo,
      int Function()? ahoraMs})
      : _ahoraMs = ahoraMs ?? (() => DateTime.now().millisecondsSinceEpoch),
        _tokens = rafaga.toDouble() {
    _ultimoMs = _ahoraMs();
  }

  /// Burst size: maximum tokens held.
  final int rafaga;

  /// Refill rate, tokens per second.
  final int porSegundo;
  final int Function() _ahoraMs;
  double _tokens;
  late int _ultimoMs;

  /// true si el mensaje entra (consume un token); false si la
  /// conexión está inundando y hay que rechazarlo sin procesar.
  ///
  /// true if the message gets in (consumes one token); false if
  /// the connection is flooding and it must be rejected without
  /// processing.
  bool permitir() {
    final ahora = _ahoraMs();
    final recarga = (ahora - _ultimoMs) * porSegundo / 1000;
    if (recarga > 0) {
      _tokens = (_tokens + recarga).clamp(0, rafaga.toDouble());
      _ultimoMs = ahora;
    }
    if (_tokens < 1) return false;
    _tokens -= 1;
    return true;
  }
}

/// El aviso `rate-limited` también tiene tope: máximo uno por
/// segundo y conexión. Sin él, el rechazo costaba casi tanto como
/// procesar: medido con banco Python, 20.000 mensajes inundados
/// generaron 19.929 NOTICE (jsonEncode + envío por cada uno), y
/// un cliente que no lee acumula ese texto sin límite en el
/// buffer de salida del WebSocket. El cliente honesto se entera
/// igual con el primer aviso; el resto se descarta en silencio.
///
/// The `rate-limited` notice is capped too: at most one per
/// second per connection. Without it, rejecting cost almost as
/// much as processing: measured with the Python bench, 20,000
/// flooded messages generated 19,929 NOTICE (jsonEncode + send
/// for each), and a client that does not read piles that text up
/// without limit in the WebSocket output buffer. The honest
/// client finds out just the same from the first notice; the
/// rest is silently dropped.
const avisoRateLimitCadaMs = 1000;

/// Texto del aviso ya codificado: es constante, no se re-codifica
/// JSON por cada mensaje rechazado.
///
/// The notice text already encoded: it is constant, JSON is not
/// re-encoded for every rejected message.
const textoAvisoRateLimit = '["NOTICE","rate-limited: máximo '
    '$mensajesPorSegundo mensajes/s por conexión '
    '(ráfaga $rafagaMensajes)"]';

/// Limitador del aviso con reloj inyectable para testearlo.
///
/// Notice limiter with an injectable clock for testing.
class AvisoLimitado {
  /// Creates the limiter; [ahoraMs] injects the clock.
  AvisoLimitado({int Function()? ahoraMs})
      : _ahoraMs = ahoraMs ?? (() => DateTime.now().millisecondsSinceEpoch);
  final int Function() _ahoraMs;
  int? _ultimoMs;

  /// true si toca avisar (y registra el aviso); false si el
  /// último aviso fue hace menos de [avisoRateLimitCadaMs].
  ///
  /// true if it is time to warn (and records the warning); false
  /// if the last warning was less than [avisoRateLimitCadaMs] ago.
  bool debeAvisar() {
    final ahora = _ahoraMs();
    if (_ultimoMs != null && ahora - _ultimoMs! < avisoRateLimitCadaMs) {
      return false;
    }
    _ultimoMs = ahora;
    return true;
  }
}

/// ¿[clave] es `#<una letra a-zA-Z>`? Sin RegExp (ver arriba).
bool _esTagLetra(String clave) {
  if (clave.length != 2 || clave.codeUnitAt(0) != 0x23) return false;
  final c = clave.codeUnitAt(1);
  return (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A);
}

/// null si el filtro crudo es aceptable; motivo si no. También
/// valida tipos: un filtro mal tipado (`kinds: ["x"]`) reventaba
/// en los getters de Filter en vez de dar CLOSED.
///
/// null if the raw filter is acceptable; the reason if not. Also
/// validates types: a mistyped filter (`kinds: ["x"]`) used to
/// blow up in Filter's getters instead of answering CLOSED.
String? motivoFiltroInvalido(Map<dynamic, dynamic> raw,
    [int maxValores = maxValoresFiltro]) {
  // Sin RegExp por filtro: corre por cada REQ/COUNT en el hilo
  // principal y un filtro puede traer 1.000 valores hex64
  // (ver hex.dart, esHexMinuscula).
  var valores = 0;
  for (final entrada in raw.entries) {
    final clave = entrada.key;
    final valor = entrada.value;
    if (clave == 'ids' ||
        clave == 'authors' ||
        (clave is String && clave.startsWith('#'))) {
      // NIP-01: el filtro de tag es #<una letra a-zA-Z>; otro #xx
      // no se ignora en silencio (matchearía todo).
      if (clave is String && clave.startsWith('#') && !_esTagLetra(clave)) {
        return 'unsupported: filtro ${ecoAcotado(clave)} no es #<una letra>';
      }
      if (valor is! List || valor.any((v) => v is! String)) {
        return 'error: filtro $clave debe ser lista de strings';
      }
      // NIP-01: ids, authors, #e y #p MUST ser hex64 exacto en
      // minúscula; los prefijos no son conformidad.
      if ((clave == 'ids' ||
              clave == 'authors' ||
              clave == '#e' ||
              clave == '#p') &&
          valor.any((v) => !esHexMinuscula(v as String, 64))) {
        return 'error: filtro $clave debe contener hex de 64 exacto';
      }
      valores += valor.length;
    } else if (clave == 'kinds') {
      if (valor is! List || valor.any((v) => v is! int || v < 0 || v > 65535)) {
        return 'error: filtro kinds debe ser lista de enteros 0..65535';
      }
      valores += valor.length;
    } else if (clave == 'search') {
      if (valor is! String) return 'error: filtro search debe ser string';
      if (valor.length > 256) {
        return 'error: filtro search de ${valor.length} caracteres, máximo 256';
      }
    } else if (clave == 'since' || clave == 'until' || clave == 'limit') {
      if (valor is! int || (clave == 'limit' && valor < 0)) {
        return 'error: filtro $clave debe ser entero'
            '${clave == 'limit' ? ' >= 0' : ''}';
      }
    }
    // Claves desconocidas se ignoran (NIP-01).
  }
  if (valores > maxValores) {
    return 'error: filtro con $valores valores, máximo $maxValores';
  }
  return null;
}
