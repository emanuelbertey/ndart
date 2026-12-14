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
  final resumen = sha256
      .convert(utf8.encode('nostr:delegation:${evento.pubkey}:$condiciones'))
      .bytes;
  final clave = '$delegante:${bytesAHex(resumen)}:$token';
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

/// Resultado de verificar el token por delegante+resumen+token.
/// Presupuesto propio: cuarto de [cache] verification_mb en
/// relay.toml, desalojo LRU por bytes (clave fija + overhead).
final _tokensVerificados = CacheLruBytes<String, bool>(
  presupuestoBytes: ConfigRelay.actual.bytesTokens,
  estimarBytes: (clave, _) => clave.length + 64,
);
