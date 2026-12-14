/// NIP-48, parte relay: eventos puenteados de otros
/// protocolos con tag `proxy`.
///
/// Forma de la spec: `["proxy", <id>, <protocol>]`, en
/// cualquier kind. El id es el del objeto de origen y debe
/// ser universalmente único sin importar el protocolo; con
/// eso el cliente reconcilia duplicados puenteados o enlaza
/// al original. El relay guarda y difunde el evento tal
/// cual: no trae el objeto de afuera ni verifica que exista
/// (eso sería salir a la red por cada EVENT).
///
/// Acá se valida la forma donde aparezca: a lo sumo un tag
/// (el objeto de origen es uno; dos orígenes serían
/// ambiguos para reconciliar), exactamente tres elementos,
/// protocolo como token en minúscula y el id según el
/// formato de la tabla de la spec para los protocolos
/// conocidos (`activitypub`/`web`: URL http(s); `rss`: URL
/// http(s) con fragmento guid; `atproto`: AT URI). La
/// lista de protocolos puede extenderse, así que uno
/// desconocido no se rechaza por desconocido: se le pide
/// id no vacío y sin espacios, que es lo mínimo para que
/// pueda ser único. `proxy` no es tag de una letra, así
/// que no se filtra por `#proxy` (NIP-01/12).
library;

import 'evento.dart';

final _protocolo = RegExp(r'^[a-z][a-z0-9_-]*$');
final _espacioOControl = RegExp(r'[\s\x00-\x1f\x7f]');
// Autoridad de un AT URI: un DID (did:método:id) o un
// handle (dominio). Sin puerto ni userinfo: la spec de
// atproto no los admite ahí.
final _did = RegExp(r'^did:[a-z]+:[A-Za-z0-9._:%-]+$');
final _handle = RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
    r'(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$');

bool _urlWeb(String valor, {required bool conFragmento}) {
  if (_espacioOControl.hasMatch(valor)) return false;
  final uri = Uri.tryParse(valor);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return false;
  }
  // rss: el fragmento lleva el guid del ítem; sin fragmento
  // el id apuntaría al feed entero, no al objeto puenteado,
  // y todos los ítems colisionarían como duplicados.
  if (conFragmento && uri.fragment.isEmpty) return false;
  return true;
}

bool _atUri(String valor) {
  if (_espacioOControl.hasMatch(valor) ||
      valor.contains('?') ||
      valor.contains('#')) {
    return false;
  }
  if (!valor.startsWith('at://')) return false;
  // Uri.tryParse rechaza el ':' del DID en la autoridad
  // (lo lee como puerto), así que se parte a mano:
  // at://<autoridad> [/colección[/rkey]].
  final resto = valor.substring('at://'.length);
  final partes = resto.split('/');
  if (partes.length > 3 || partes.any((p) => p.isEmpty)) return false;
  final autoridad = partes.first;
  if (!_did.hasMatch(autoridad) && !_handle.hasMatch(autoridad)) {
    return false;
  }
  // Colección (NSID con puntos) y rkey sin espacios ya
  // quedaron cubiertos; solo se exige que no vengan vacíos,
  // chequeado arriba.
  return true;
}

/// null si el evento está bien formado según NIP-48.
String? motivoPuenteadoInvalido(Evento evento) {
  if (!evento.tieneTag('proxy')) return null;
  var vistos = 0;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'proxy') continue;
    vistos++;
    if (vistos > 1) {
      return 'invalid: tag proxy duplicado, el objeto de '
          'origen es uno (NIP-48)';
    }
    if (t.length != 3) {
      return 'invalid: tag proxy debe ser '
          '["proxy", <id>, <protocol>] (NIP-48)';
    }
    final id = t[1];
    final protocolo = t[2];
    if (!_protocolo.hasMatch(protocolo)) {
      return 'invalid: protocolo proxy "$protocolo" no es '
          'un token en minúscula (NIP-48)';
    }
    final bien = switch (protocolo) {
      'activitypub' || 'web' => _urlWeb(id, conFragmento: false),
      'rss' => _urlWeb(id, conFragmento: true),
      'atproto' => _atUri(id),
      _ => id.isNotEmpty && !_espacioOControl.hasMatch(id),
    };
    if (!bien) {
      return 'invalid: id proxy "$id" no tiene el formato '
          'de $protocolo (NIP-48)';
    }
  }
  return null;
}
