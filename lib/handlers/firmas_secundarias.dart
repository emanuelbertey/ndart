/// Firmas secundarias de un EVENT al pool de isolates: el
/// token de delegación NIP-26 y el evento embebido (repost
/// NIP-18, zap request NIP-57, pedido DVM NIP-90, post
/// aprobado NIP-72, prueba NIP-CC).
///
/// La firma de afuera ya va al pool (event_handler.dart),
/// pero las secundarias las verificaban los validadores de
/// forma sincrónicas en el hilo principal, solo cacheadas
/// por id+sig/token: repetir la misma firma pegaba en el
/// cache, pero variar la basura en cada EVENT —pre-firmados
/// offline, firma de afuera válida— forzaba un Schnorr
/// sincrónico (~1,7 ms) por evento en el hilo que atiende
/// WS/SQLite/difusión, dentro de la cadena ordenada.
/// Medido con banco/bench_firma_secundaria.py (usuarios
/// Python por WS, 8 conexiones x 25 EVENT, mitad token
/// delegation basura y mitad repost con embebido basura):
/// antes, basura distinta drenaba en 1.033 ms de mediana
/// (194 EVENT/s) con el REQ honesto en 8,4 ms, contra
/// 763 ms (262 EVENT/s) y 7,1 ms repitiendo la misma
/// basura (cache); con el pool, basura distinta drena en
/// 910 ms (220 EVENT/s) y el REQ honesto baja a 3,7 ms.
/// El drenaje sigue acotado por CPU (la Schnorr no
/// desaparece, se mueve a los isolates); lo que se libera
/// es el hilo principal.
///
/// Acá se extraen las secundarias con lo barato (forma del
/// tag, JSON acotado, hash del id embebido) y, solo si
/// faltan en su cache, se mandan al mismo pool que la firma
/// de afuera, en paralelo con ella; al volver siembran el
/// cache y el validador de siempre las encuentra sin
/// re-verificar. La semántica no cambia: los validadores
/// siguen decidiendo con el mismo resultado, solo cambia
/// en qué isolate se calculó. Si la cola del pool está
/// llena, el handler rechaza `rate-limited` como con la
/// firma de afuera, en vez de caer a la verificación
/// sincrónica que esto evita. Con el pool desactivado no
/// se manda nada y queda el camino histórico sincrónico.
///
/// Secondary signatures of an EVENT, sent to the isolate
/// pool: the NIP-26 delegation token and the embedded
/// event (NIP-18 repost, NIP-57 zap request, NIP-90 DVM
/// job, NIP-72 approved post, NIP-CC proof). The outer
/// signature already goes to the pool, but the secondary
/// ones were verified synchronously on the main thread by
/// the shape validators, only cached by id+sig/token, so
/// varying the garbage in every EVENT forced a synchronous
/// Schnorr check per event on the thread serving
/// WebSocket, SQLite and broadcast. Here they are extracted
/// with the cheap checks and, only when missing from their
/// cache, sent to the same pool in parallel with the outer
/// signature; on return they seed the cache and the usual
/// validator finds the result without re-verifying. If the
/// pool queue is full the handler rejects with
/// `rate-limited`, as with the outer signature. With the
/// pool disabled nothing is sent and the historical
/// synchronous path remains.
library;

import '../delegation.dart';
import '../event.dart';
import '../hex.dart';
import '../limites.dart';
import '../pool_verificacion.dart';

/// Manda al [pool] las firmas secundarias de [evento] que
/// faltan en cache y devuelve los futuros que siembran
/// cada cache al completar (el handler los espera dentro
/// de la cadena, antes de validar). Lista vacía si no hay
/// nada que mandar; null si la cola del pool está llena y
/// el EVENT debe rechazarse `rate-limited` sin guardar.
///
/// Sends the secondary signatures of [evento] missing from
/// cache to [pool] and returns the futures that seed each
/// cache on completion (the handler awaits them inside the
/// chain, before validating). Empty when there is nothing
/// to send; null when the pool queue is full and the EVENT
/// must be rejected `rate-limited` without storing.
List<Future<void>>? enviarFirmasSecundarias(
    PoolVerificacion pool, Event evento) {
  if (!pool.activo) return const [];
  final futuros = <Future<void>>[];

  // Token de delegación (cualquier kind): forma barata en
  // delegacion.dart; las condiciones contra kind/created_at
  // las prueba el validador fuera del cache, como siempre.
  final token = tokenDelegacion(evento);
  if (token != null && cachedDelegationToken(token.clave) == null) {
    final firma =
        pool.verificar(token.delegante, bytesToHex(token.resumen), token.token);
    if (firma == null) return null;
    futuros.add(firma.then((resultado) =>
        cacheDelegationToken(token.clave, resultado == ResultadoFirma.valida)));
  }

  // Event embebido: un solo lugar según el kind, el mismo
  // que mira su validador. Extraerlo cuesta el JSON acotado
  // + hash del id que el validador va a repetir; a cambio
  // la Schnorr sale del hilo principal. Si el embebido no
  // parsea o su id no cierra, el validador rechaza sin
  // llegar a la firma y acá no se manda nada.
  final texto = _textoEmbebido(evento);
  if (texto != null) {
    final embebido = _embebidoDe(texto);
    if (embebido != null &&
        Event.signatureInCache(embebido.id, embebido.sig) == null) {
      final firma = pool.verificar(embebido.pubkey, embebido.id, embebido.sig);
      if (firma == null) return null;
      futuros.add(firma.then((resultado) => Event.storeSignatureInCache(
          embebido.id, embebido.sig, resultado == ResultadoFirma.valida)));
    }
  }
  return futuros;
}

/// El texto JSON del evento embebido que el validador de
/// [evento] va a verificar, o null si su kind no embebe
/// ninguno (o el tag no es único, caso que el validador
/// rechaza antes de la firma).
///
/// The JSON text of the embedded event the validator of
/// [evento] will verify, or null when its kind embeds none.
String? _textoEmbebido(Event evento) {
  switch (evento.kind) {
    case 6: // repost NIP-18: content
    case 16: // repost genérico NIP-18: content
    case 4550: // aprobación NIP-72: content
      final contenido = evento.content.trim();
      return contenido.isEmpty ? null : contenido;
    case 9735: // zap receipt NIP-57: tag description
      return _tagUnico(evento, 'description');
    case 7516: // log NIP-CC: tag verification
      return _tagUnico(evento, 'verification');
    default:
      // Resultado/feedback DVM NIP-90: tag request. El
      // pedido (5000-5999) no embebe ninguno.
      if (evento.kind >= 6000 && evento.kind <= 7000) {
        return _tagUnico(evento, 'request');
      }
      return null;
  }
}

/// Valor del único tag [nombre] de dos elementos, o null
/// si falta, se repite o trae otra forma.
///
/// The value of the single two-element [nombre] tag, or
/// null when it is missing, repeated or misshapen.
String? _tagUnico(Event evento, String nombre) {
  if (!evento.hasTag(nombre)) return null;
  List<String>? unico;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != nombre) continue;
    if (unico != null) return null;
    unico = t;
  }
  return unico != null && unico.length == 2 ? unico[1] : null;
}

/// El evento embebido en [texto] si parsea y su id cierra
/// con el hash (validateWithoutSignature, como exige el cache de
/// firmas); si no, null y el validador rechaza por forma.
///
/// The event embedded in [texto] when it parses and its
/// id matches its hash; otherwise null and the validator
/// rejects on shape.
Event? _embebidoDe(String texto) {
  final Event? embebido;
  try {
    embebido = Event.fromJson(jsonDecodeAcotado(texto));
  } catch (_) {
    return null;
  }
  if (embebido == null || embebido.validateWithoutSignature() != null) {
    return null;
  }
  return embebido;
}
