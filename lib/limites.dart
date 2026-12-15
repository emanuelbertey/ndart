/// Límites propios del relay (seguridad/concurrencia): sin topes,
/// un solo cliente bloquea el isolate entero — medido con
/// banco/limites.py: un filtro de 5.000 autores tardó 2.596 ms en
/// armar el SQL, un evento de 200 KB entró y se guardó, y 30
/// suscripciones no tuvieron tope. Se declaran en NIP-11
/// (`limitation`) y se aplican antes del trabajo caro (parsear
/// JSON gigante, verificar Schnorr, consultar SQLite).
library;

import 'hex.dart';

/// Tamaño máximo de un mensaje WS entrante, en caracteres
/// (≈ bytes: el UTF-8 nunca ocupa menos que los code units).
/// Ojo: este tope mira el mensaje ya ensamblado, así que el
/// transporte acota antes los bytes ensamblados a 3x este
/// valor y no negocia permessage-deflate (ver
/// conexion_ws.dart): con compresión, 65 KB en el cable
/// inflaban 64 MB antes del tope, y fragmentando sin FIN se
/// acumulaba sin límite.
const maxMensaje = 131072; // 128 KiB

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
const maxAdelantoCreatedAtSegundos = 900;

/// Suscripciones vivas por conexión.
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
/// cada uno pagaba serializar + SHA-256 de 110 KB en el hilo
/// principal (validarSinFirma) antes de mirar el challenge, y
/// es repetible 20 veces/s por conexión x100 por IP. El tope
/// se chequea antes de hashear y el escaneo corta apenas se
/// pasa (un tag con 40.000 elementos vacíos tampoco se recorre
/// entero); 8.192 caracteres sobra para una URL de relay larga
/// y deja el hash en ~10 µs.
const maxTamanoAuth = 8192;
const maxTagsAuth = 32;
const maxElementosTagsAuth = 128;

/// true si un evento de autenticación supera [maxTamanoAuth] /
/// [maxTagsAuth] / [maxElementosTagsAuth] (ver arriba).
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
const maxConexionesPorIp = 100;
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
const rafagaControlWs = 20;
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
const maxEcoId = 64;
const maxEcoControl = 512;

/// [valor] truncado a [maximo] runas para devolverlo en eco.
/// Por runas y no por code units: cortar un par surrogate al
/// medio dejaría un surrogate suelto en el JSON de salida.
String ecoAcotado(String valor, [int maximo = maxEcoId]) =>
    valor.length <= maximo
        ? valor
        : String.fromCharCodes(valor.runes.take(maximo));

/// Filtros por mensaje REQ.
const maxFiltros = 10;

/// Valores totales por filtro (ids + authors + kinds + tags `#x`):
/// cada valor es un parámetro SQL y una condición OR.
const maxValoresFiltro = 1000;

/// Filas máximas por filtro en un REQ, pida lo que pida el cliente
/// (sin `limit` también: devolver 30.000 filas costaba ~187 ms).
const maxLimit = 1000;

/// Tags por evento: cada tag de una letra se indexa en event_tags.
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
const rafagaMensajes = 60;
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
const rafagaHttpPorIp = 60;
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
const rafagaUpgradePorIp = 120;
const upgradesPorIpPorSegundo = 20;
const rafagaUpgradeTotal = 1000;
const upgradesTotalesPorSegundo = 100;

/// Cubeta de tokens con reloj inyectable para testearla sin
/// esperar tiempo real.
class CubetaTokens {
  CubetaTokens(
      {this.rafaga = rafagaMensajes,
      this.porSegundo = mensajesPorSegundo,
      int Function()? ahoraMs})
      : _ahoraMs = ahoraMs ?? (() => DateTime.now().millisecondsSinceEpoch),
        _tokens = rafaga.toDouble() {
    _ultimoMs = _ahoraMs();
  }
  final int rafaga;
  final int porSegundo;
  final int Function() _ahoraMs;
  double _tokens;
  late int _ultimoMs;

  /// true si el mensaje entra (consume un token); false si la
  /// conexión está inundando y hay que rechazarlo sin procesar.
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
const avisoRateLimitCadaMs = 1000;

/// Texto del aviso ya codificado: es constante, no se re-codifica
/// JSON por cada mensaje rechazado.
const textoAvisoRateLimit = '["NOTICE","rate-limited: máximo '
    '$mensajesPorSegundo mensajes/s por conexión '
    '(ráfaga $rafagaMensajes)"]';

/// Limitador del aviso con reloj inyectable para testearlo.
class AvisoLimitado {
  AvisoLimitado({int Function()? ahoraMs})
      : _ahoraMs = ahoraMs ?? (() => DateTime.now().millisecondsSinceEpoch);
  final int Function() _ahoraMs;
  int? _ultimoMs;

  /// true si toca avisar (y registra el aviso); false si el
  /// último aviso fue hace menos de [avisoRateLimitCadaMs].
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
/// en los getters de Filtro en vez de dar CLOSED.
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
