/// NIP-26, parte relay: firma delegada con tag `delegation`.
///
/// Forma de la spec: `["delegation", &lt;pubkey delegante>,
/// &lt;condiciones>, &lt;token>]`, donde el token es la firma
/// Schnorr (64 bytes hex) del delegante sobre
/// `sha256("nostr:delegation:<pubkey del delegado>:<condiciones>")`
/// y el evento lo firma el delegado con su propia clave.
/// Condiciones unidas por `&`: `kind=<n>` (si hay varias,
/// alcanza que el kind del evento sea una de ellas, como en
/// el ejemplo `kind=0&kind=1` de la spec) y cotas estrictas
/// `created_at><ts>` / `created_at<<ts>`, que deben cumplirse
/// todas. Sin condiciones no hay delegación que valga: sería
/// un permiso sin límites y las implementaciones de cliente
/// se niegan a crearla.
///
/// La spec está marcada `unrecommended` ("adds unnecessary
/// burden for little gain"), pero si el tag viene, viene
/// firmado por otro: un token que no verifica o unas
/// condiciones que el evento no cumple son una atribución
/// falsa al delegante, así que el relay lo rechaza en vez de
/// guardarlo y difundirlo como si delegara. Sin tag, el
/// evento entra como siempre. El evento se guarda bajo la
/// pubkey del delegado, que es quien lo firmó (NIP-01); la
/// spec no pide indexarlo bajo el delegante, atribuirlo es
/// del cliente que lee el tag. Como no es tag de una letra,
/// no se filtra por `#delegation` (NIP-01/12).
///
/// NIP-26, relay side: delegated signing with the
/// `delegation` tag.
///
/// Spec shape: `["delegation", &lt;delegator pubkey&gt;,
/// &lt;conditions&gt;, &lt;token&gt;]`, where the token is the
/// delegator's Schnorr signature (64 bytes hex) over
/// `sha256("nostr:delegation:&lt;delegate pubkey&gt;:&lt;conditions&gt;")`
/// and the delegate signs the event with its own key.
/// Conditions are joined by `&amp;`: `kind=&lt;n&gt;` (with several
/// of them, the event kind only has to be one of them, as in
/// the spec example `kind=0&amp;kind=1`) and strict bounds
/// `created_at&gt;&lt;ts&gt;` / `created_at&lt;&lt;ts&gt;`, all of which
/// must hold. With no conditions there is no valid
/// delegation: it would be an unbounded permission, and
/// client implementations refuse to create one.
///
/// The spec is marked `unrecommended` ("adds unnecessary
/// burden for little gain"), but when the tag is present it
/// claims someone else signed for it: a token that does not
/// verify, or conditions the event does not meet, are a
/// false attribution to the delegator, so the relay rejects
/// the event instead of storing and broadcasting it as if
/// delegated. Without the tag, the event is accepted as
/// usual. The event is stored under the delegate's pubkey,
/// who is who signed it (NIP-01); the spec does not ask to
/// index it under the delegator, attribution is up to the
/// client reading the tag. Since it is not a single-letter
/// tag, it cannot be filtered by `#delegation` (NIP-01/12).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'claves.dart';
import 'evento.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'config_relay.dart';
import 'verificar.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex128 = RegExp(r'^[0-9a-f]{128}$');
final _condKind = RegExp(r'^kind=(\d+)$');
final _condCreado = RegExp(r'^created_at([<>])(\d+)$');

/// Arma el tag firmando el token con la clave del delegante;
/// [condiciones] tal cual va a viajar en el evento.
///
/// Builds the tag, signing the token with the delegator's
/// key; [condiciones] is used exactly as it will travel in
/// the event (for example `kind=1&amp;created_at&gt;1700000000`).
/// [pubkeyDelegado] is the delegate's hex pubkey, the one
/// that will sign the event itself.
List<String> tagDelegacion(
    ClavesNostr delegante, String pubkeyDelegado, String condiciones) {
  final resumen = sha256
      .convert(utf8.encode('nostr:delegation:$pubkeyDelegado:$condiciones'))
      .bytes;
  return [
    'delegation',
    delegante.publica,
    condiciones,
    delegante.firmar(resumen),
  ];
}

/// null si el evento está bien formado según NIP-26 (o no
/// trae tag `delegation`).
///
/// Null when the event is well formed under NIP-26 (or
/// carries no `delegation` tag at all); otherwise the
/// rejection reason. Checks, in order: a single well-shaped
/// tag, hex delegator pubkey and token, non-empty supported
/// conditions met by the event kind and `created_at`, and
/// finally that the token verifies against the delegator
/// pubkey, the event pubkey and the exact conditions.
String? motivoDelegacionInvalida(Evento evento) {
  if (!evento.tieneTag('delegation')) return null;
  List<String>? tag;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'delegation') continue;
    if (tag != null) {
      return 'invalid: tag delegation duplicado (NIP-26)';
    }
    tag = t;
  }
  final t = tag!;
  if (t.length != 4) {
    return 'invalid: tag delegation debe ser '
        '["delegation", <pubkey>, <condiciones>, <token>] '
        '(NIP-26)';
  }
  final delegante = t[1];
  final condiciones = t[2];
  final token = t[3];
  if (!_hex64.hasMatch(delegante)) {
    return 'invalid: pubkey delegante no es hex de 32 bytes '
        '(NIP-26)';
  }
  if (!_hex128.hasMatch(token)) {
    return 'invalid: token de delegación no es firma hex de '
        '64 bytes (NIP-26)';
  }
  if (condiciones.isEmpty) {
    return 'invalid: delegación sin condiciones (NIP-26)';
  }
  final kindsPermitidos = <int>{};
  for (final condicion in condiciones.split('&')) {
    final mk = _condKind.firstMatch(condicion);
    if (mk != null) {
      final kind = int.tryParse(mk[1]!);
      if (kind == null) {
        return 'invalid: condición kind fuera de rango '
            '(NIP-26)';
      }
      kindsPermitidos.add(kind);
      continue;
    }
    final mc = _condCreado.firstMatch(condicion);
    if (mc != null) {
      final cota = int.tryParse(mc[2]!);
      if (cota == null) {
        return 'invalid: condición created_at fuera de rango '
            '(NIP-26)';
      }
      final cumple =
          mc[1] == '>' ? evento.createdAt > cota : evento.createdAt < cota;
      if (!cumple) {
        return 'invalid: created_at fuera de las condiciones '
            'de delegación (NIP-26)';
      }
      continue;
    }
    return 'invalid: condición de delegación no soportada '
        '(NIP-26)';
  }
  if (kindsPermitidos.isNotEmpty && !kindsPermitidos.contains(evento.kind)) {
    return 'invalid: kind ${evento.kind} fuera de las '
        'condiciones de delegación (NIP-26)';
  }
  // Recién acá lo caro: el token ata delegante, delegado y
  // condiciones exactas; cambiar cualquiera lo invalida. El
  // resultado se cachea acotado como en Evento.validar: el
  // mismo tag viaja en cada nota del delegado y en cada
  // re-publicación del duplicado exacto (que saltea la firma
  // de afuera), así que sin cache cada EVENT pagaba la
  // Schnorr sincrónica en el hilo principal
  // (banco/bench_delegacion.py). La clave es de tamaño fijo
  // (delegante + resumen + token, todo hex validado arriba):
  // las condiciones crudas pueden ocupar casi todo el mensaje
  // y no quedan retenidas en el cache. Las condiciones contra
  // kind/created_at ya se probaron arriba, fuera del cache:
  // lo cacheado es solo si el token verifica para ese resumen.
  // Only now the expensive part: the token binds delegator,
  // delegate and the exact conditions, so changing any of
  // them invalidates it. The result is cached with a bounded
  // budget, as in Evento.validar: the same tag travels on
  // every note from the delegate and on every re-publication
  // of the exact duplicate (which skips the outer signature),
  // so without the cache every EVENT paid the synchronous
  // Schnorr check on the main thread. The key is fixed-size
  // (delegator + digest + token, all hex validated above):
  // the raw conditions can take almost the whole message and
  // are not retained in the cache. The kind/created_at
  // conditions were already checked above, outside the
  // cache: what is cached is only whether the token verifies
  // for that digest.
  final resumen = resumenDelegacion(evento.pubkey, condiciones);
  final clave = claveTokenDelegacion(delegante, resumen, token);
  var verifica = _tokensVerificados[clave];
  if (verifica == null) {
    verifica = verificarFirma(delegante, resumen, token);
    _tokensVerificados.guardar(clave, verifica);
  }
  if (!verifica) {
    return 'invalid: token de delegación no verifica '
        '(NIP-26)';
  }
  return null;
}

/// Resumen que firma el token: sha256 de
/// `nostr:delegation:<delegado>:<condiciones>`.
///
/// The digest the token signs: SHA-256 of
/// `nostr:delegation:<delegate>:<conditions>`.
List<int> resumenDelegacion(String pubkeyDelegado, String condiciones) => sha256
    .convert(utf8.encode('nostr:delegation:$pubkeyDelegado:$condiciones'))
    .bytes;

/// Clave del cache de tokens para (delegante, resumen,
/// token): tamaño fijo, sin retener las condiciones crudas.
///
/// The token-cache key for (delegator, digest, token):
/// fixed size, without retaining the raw conditions.
String claveTokenDelegacion(
        String delegante, List<int> resumen, String token) =>
    '$delegante:${bytesAHex(resumen)}:$token';

/// El token de delegación de [evento] listo para verificar
/// en otro isolate, o null si no trae tag `delegation`
/// único y bien formado (forma barata: 4 elementos, hex y
/// condiciones no vacías; las condiciones contra kind/
/// created_at las sigue probando [motivoDelegacionInvalida]
/// fuera del cache). Lo usa el handler EVENT para mandar
/// el token al pool solo si falta en el cache
/// (handlers/firmas_secundarias.dart): sin eso, variar el
/// token en cada EVENT forzaba la Schnorr sincrónica en el
/// hilo principal, porque el cache solo cubre el mismo
/// token repetido.
///
/// The delegation token of [evento] ready to verify on
/// another isolate, or null when it carries no single
/// well-shaped `delegation` tag. The EVENT handler uses it
/// to send the token to the pool only when it is missing
/// from the cache.
({String delegante, List<int> resumen, String token, String clave})?
    tokenDelegacion(Evento evento) {
  if (!evento.tieneTag('delegation')) return null;
  List<String>? tag;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'delegation') continue;
    if (tag != null) return null; // duplicado: lo rechaza el validador
    tag = t;
  }
  final t = tag!;
  if (t.length != 4 ||
      !_hex64.hasMatch(t[1]) ||
      t[2].isEmpty ||
      !_hex128.hasMatch(t[3])) {
    return null;
  }
  final resumen = resumenDelegacion(evento.pubkey, t[2]);
  return (
    delegante: t[1],
    resumen: resumen,
    token: t[3],
    clave: claveTokenDelegacion(t[1], resumen, t[3]),
  );
}

/// Resultado ya cacheado del token con [clave], o null si
/// nunca se verificó.
///
/// The cached result of the token under [clave], or null
/// if it was never verified.
bool? tokenDelegacionEnCache(String clave) => _tokensVerificados[clave];

/// Guarda en el cache el resultado de verificar el token
/// con [clave] hecho en otro isolate (el pool), para que
/// [motivoDelegacionInvalida] lo encuentre y no
/// re-verifique sincrónico.
///
/// Stores in the cache the token result under [clave]
/// computed on another isolate (the pool), so
/// [motivoDelegacionInvalida] finds it instead of
/// re-verifying synchronously.
void guardarTokenDelegacionEnCache(String clave, bool verifica) =>
    _tokensVerificados.guardar(clave, verifica);

/// Resultado de verificar el token por delegante+resumen+token.
/// Presupuesto propio: cuarto de [cache] verification_mb en
/// relay.toml, desalojo LRU por bytes (clave fija + overhead).
///
/// Token verification result by delegator+digest+token. Own
/// budget: a quarter of the [cache] verification_mb in
/// relay.toml, LRU eviction by bytes (fixed key + overhead).
final _tokensVerificados = CacheLruBytes<String, bool>(
  presupuestoBytes: ConfigRelay.actual.bytesTokens,
  estimarBytes: (clave, _) => clave.length + 64,
);
