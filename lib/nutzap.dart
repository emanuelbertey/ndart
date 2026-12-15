/// NIP-61 nutzaps, parte relay: un nutzap es un token Cashu
/// P2PK donde el pago mismo es el recibo. El relay no habla con
/// el mint, no verifica DLEQ contra su keyset ni sabe si el
/// proof ya se gastó (eso es del cliente que cobra y del
/// observador, como dice la spec): valida la forma para que un
/// 9321 roto —proof sin lock P2PK, locks mezclados a claves
/// distintas, sin destinatario, sin mint— no se guarde ni se
/// difunda como si fuera plata cobrable.
///
/// Kind 10019 (reemplazable, reemplazo genérico NIP-01): cómo
/// mandarle ecash al autor. Al menos un `relay` ws(s) donde
/// lee los nutzaps, al menos un `mint` http(s) que acepta (con
/// unidades base opcionales como marcas: `sat`, `usd`, …) y
/// exactamente un `pubkey` P2PK: la clave de la billetera
/// NIP-60, nunca la identidad Nostr del autor (MUST de la
/// spec). Se acepta en hex64 x-only —el cliente le antepone
/// `02` al lockear, como manda la spec— o ya con el `02`
/// puesto (66 hex), que es como lo publican algunos clientes.
/// `content` vacío.
///
/// Kind 9321: el nutzap. Uno o más tags `proof`, cada uno un
/// proof Cashu en JSON: `amount` entero positivo, `id` de
/// keyset (hex16, o hex66 `01…` de keysets v2), `C` punto
/// comprimido y `secret` P2PK de NUT-11
/// (`["P2PK",{"nonce":<hex64>,"data":"02<hex64>",…}]`), con
/// `dleq` opcional bien formado si viene (el ejemplo de la
/// spec no lo trae, así que no se exige). Todos los proofs
/// lockeados a la misma clave: mezclar locks inflaría el
/// monto que el destinatario puede cobrar. Sin proof repetido
/// (mismo `secret`/`C` contado dos veces). Exactamente un `u`
/// con la URL http(s) del mint, exactamente un `p` con el
/// destinatario, `unit` opcional (sin tag vale `sat`), a lo
/// sumo un `e` al evento nutzapeado (hint ws(s) opcional) y/o
/// un `a` a su coordenada direccionable, y `k` opcional con
/// el kind nutzapeado (si hay `a`, tiene que coincidir).
/// `content` es el comentario opcional.
///
/// El cobro se registra con el historial 7376 de NIP-60: el
/// `e` público `redeemed` más el `p` del emisor (eso lo deja
/// pasar cashu.dart). Que el mint sea uno de los del 10019
/// del destinatario y que el lock sea su `pubkey` lo chequea
/// el cliente observador: el relay no ata el 9321 a un 10019
/// que puede no tener guardado ni estar actualizado.
///
/// Tags desconocidos pasan (`alt`, `t`, … los validan sus
/// NIP), como en el resto de los validadores.///
/// NIP-61 nutzaps, relay side: a nutzap is a P2PK Cashu token
/// where the payment itself is the receipt. The relay does
/// not talk to the mint, does not verify DLEQ against its
/// keyset and does not know whether the proof was already
/// spent (that belongs to the redeeming client and the
/// observer, as the spec says): it validates the shape so a
/// broken 9321 — a proof without a P2PK lock, locks mixed
/// across different keys, no recipient, no mint — is neither
/// stored nor broadcast as if it were redeemable money.
///
/// Kind 10019 (replaceable, generic NIP-01 replacement): how
/// to send ecash to the author. At least one ws(s) `relay`
/// where they read nutzaps, at least one http(s) `mint` they
/// accept (with optional base units as markers: `sat`,
/// `usd`, …) and exactly one P2PK `pubkey`: the NIP-60
/// wallet key, never the author's Nostr identity (a MUST in
/// the spec). Accepted as x-only hex64 — the client prepends
/// `02` when locking, as the spec requires — or already
/// prefixed with `02` (66 hex), which is how some clients
/// publish it. Empty `content`.
///
/// Kind 9321: the nutzap. One or more `proof` tags, each a
/// Cashu proof in JSON: positive integer `amount`, keyset
/// `id` (hex16, or hex66 starting `01` for v2 keysets),
/// compressed point `C` and a NUT-11 P2PK `secret` (a list
/// whose first element is `P2PK` and whose second is an
/// object with a hex64 `nonce` and `data` holding `02`
/// followed by hex64), with a well-formed optional `dleq`
/// when present (the spec example does not carry one, so it
/// is not required). All proofs locked to the same key:
/// mixing locks would inflate the amount the recipient can
/// redeem. No repeated proof (the same `secret`/`C` counted
/// twice). Exactly one `u` with the mint's http(s) URL,
/// exactly one `p` with the recipient, optional `unit`
/// (without the tag it means `sat`), at most one `e` to the
/// nutzapped event (optional ws(s) hint) and/or one `a` to
/// its addressable coordinate, and optional `k` with the
/// nutzapped kind (with an `a`, it must match). `content` is
/// the optional comment.
///
/// Redemption is recorded with the NIP-60 history 7376: the
/// public `redeemed` `e` plus the sender's `p` (cashu.dart
/// lets that through). Whether the mint is one of the
/// recipient's 10019 mints and the lock is their `pubkey`
/// is checked by the observing client: the relay does not
/// tie the 9321 to a 10019 it may not have stored or may
/// hold outdated.
///
/// Unknown tags pass through (`alt`, `t`, … are validated by
/// their own NIPs), as in the rest of the validators.
library;


import 'evento.dart';
import 'limites.dart';

/// Kind 10019: how to send ecash to the author (relays,
/// accepted mints and the P2PK wallet pubkey).
const kindInfoNutzap = 10019;

/// Kind 9321: a nutzap, P2PK-locked Cashu proofs sent to a
/// recipient.
const kindNutzap = 9321;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _sinEspacios = RegExp(r'^\S+$');
final _unidad = RegExp(r'^[a-z][a-z0-9_-]*$');
final _keysetId = RegExp(r'^([0-9a-f]{16}|01[0-9a-f]{64})$');
final _puntoComprimido = RegExp(r'^0[23][0-9a-f]{64}$');
final _kindCanonico = RegExp(r'^(0|[1-9]\d*)$');

String _invalido(String detalle) => 'invalid: $detalle (NIP-61)';

bool _url(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      esquemas.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      _sinEspacios.hasMatch(valor);
}

/// Clave P2PK del tag `pubkey` en forma x-only, o null si no
/// tiene forma (hex64, o `02` + hex64 ya prefijada).
String? _claveP2pk(String valor) {
  if (_hex64.hasMatch(valor)) return valor;
  if (valor.length == 66 &&
      valor.startsWith('02') &&
      _hex64.hasMatch(valor.substring(2))) {
    return valor.substring(2);
  }
  return null;
}

/// Lock P2PK (`data` del secret NUT-11) de un proof, o motivo
/// de rechazo en el segundo elemento.
(String?, String?) _lockDeProof(dynamic proof) {
  if (proof is! Map) {
    return (null, _invalido('tag proof debe ser un objeto JSON Cashu'));
  }
  for (final campo in proof.keys) {
    if (!{'amount', 'id', 'secret', 'C', 'dleq'}.contains(campo)) {
      return (
        null,
        _invalido('proof con campo "$campo" desconocido: un proof '
            'de nutzap lleva amount/id/secret/C y dleq opcional; '
            'un witness es de gasto, no de nutzap')
      );
    }
  }
  final amount = proof['amount'];
  if (amount is! int || amount <= 0) {
    return (null, _invalido('proof amount debe ser entero positivo'));
  }
  final id = proof['id'];
  if (id is! String || !_keysetId.hasMatch(id)) {
    return (
      null,
      _invalido('proof id debe ser el keyset id hex16 (o hex66 01… v2)')
    );
  }
  final c = proof['C'];
  if (c is! String || !_puntoComprimido.hasMatch(c)) {
    return (null, _invalido('proof C debe ser punto comprimido 02/03 + hex64'));
  }
  final dleq = proof['dleq'];
  if (dleq != null) {
    if (dleq is! Map ||
        dleq.length != 3 ||
        !['e', 's', 'r'].every(
            (k) => dleq[k] is String && _hex64.hasMatch(dleq[k] as String))) {
      return (
        null,
        _invalido('proof dleq debe ser {"e","s","r"} en hex64 (NUT-12)')
      );
    }
  }
  final secret = proof['secret'];
  if (secret is! String) {
    return (null, _invalido('proof secret debe ser string'));
  }
  dynamic secreto;
  try {
    secreto = jsonDecodeAcotado(secret);
  } catch (_) {
    secreto = null;
  }
  // Sin lock P2PK el proof lo gasta cualquiera que lo lea del
  // relay: no es un nutzap, es plata tirada en público.
  if (secreto is! List ||
      secreto.length != 2 ||
      secreto[0] != 'P2PK' ||
      secreto[1] is! Map) {
    return (
      null,
      _invalido('proof secret debe ser P2PK de NUT-11: '
          '["P2PK",{"nonce":<hex64>,"data":"02<hex64>"}]; sin lock '
          'lo gasta cualquiera que lo lea')
    );
  }
  final datos = secreto[1] as Map;
  final nonce = datos['nonce'];
  if (nonce is! String || !_hex64.hasMatch(nonce)) {
    return (null, _invalido('secret P2PK nonce debe ser hex64'));
  }
  final data = datos['data'];
  if (data is! String ||
      !data.startsWith('02') ||
      !_hex64.hasMatch(data.substring(2))) {
    return (
      null,
      _invalido('secret P2PK data debe ser "02" + hex64: la clave '
          'del 10019 del destinatario con el prefijo de la spec')
    );
  }
  final tags = datos['tags'];
  if (tags != null &&
      (tags is! List ||
          tags.any((t) =>
              t is! List ||
              t.isEmpty ||
              t.any((v) => v is! String || v.isEmpty)))) {
    return (
      null,
      _invalido('secret P2PK tags debe ser lista de listas de strings')
    );
  }
  for (final campo in datos.keys) {
    if (!{'nonce', 'data', 'tags'}.contains(campo)) {
      return (null, _invalido('secret P2PK con campo "$campo" desconocido'));
    }
  }
  return (data, null);
}

/// null si no es un kind NIP-61 o si está bien formado; motivo
/// de rechazo si no.
///
/// Returns null when [evento] is not a NIP-61 kind or is
/// well formed; otherwise the rejection reason. Checks the
/// `relay`/`mint`/`pubkey` tags on the info event (10019)
/// and the P2PK-locked `proof` tags, `u`, `p`, `unit`, `e`,
/// `a` and `k` on the nutzap (9321), as described in the
/// library documentation.
String? motivoNutzapInvalido(Evento evento) {
  if (evento.kind != kindInfoNutzap && evento.kind != kindNutzap) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  if (evento.kind == kindInfoNutzap) {
    if (evento.content.isNotEmpty) {
      return _invalido('info kind 10019 con content vacío: relays, '
          'mints y pubkey P2PK van en tags');
    }
    final relays = tags('relay');
    if (relays.isEmpty) {
      return _invalido('info kind 10019 sin tag relay: no dice dónde '
          'lee los nutzaps');
    }
    final vistosRelay = <String>{};
    for (final tag in relays) {
      if (tag.length != 2 || !_url(tag[1], {'ws', 'wss'})) {
        return _invalido('tag relay de 10019 debe ser ["relay", <ws(s)>]');
      }
      if (!vistosRelay.add(tag[1])) {
        return _invalido('tag relay repetido en 10019: ${tag[1]}');
      }
    }
    final mints = tags('mint');
    if (mints.isEmpty) {
      return _invalido('info kind 10019 sin tag mint: no acepta '
          'ningún mint, no hay cómo nutzapearle');
    }
    final vistosMint = <String>{};
    for (final tag in mints) {
      if (tag.length < 2 || !_url(tag[1], {'http', 'https'})) {
        return _invalido('tag mint de 10019 debe ser ["mint", <http(s)>, '
            '<unidad>…] con la URL del mint');
      }
      if (!vistosMint.add(tag[1])) {
        return _invalido('tag mint repetido en 10019: ${tag[1]}');
      }
      final unidades = <String>{};
      for (final unidad in tag.sublist(2)) {
        if (!_unidad.hasMatch(unidad)) {
          return _invalido('unidad "$unidad" del tag mint debe ser '
              'token en minúscula (sat, usd, …)');
        }
        if (!unidades.add(unidad)) {
          return _invalido('unidad "$unidad" repetida en tag mint');
        }
      }
    }
    final pubkeys = tags('pubkey');
    if (pubkeys.length != 1 || pubkeys.single.length != 2) {
      return _invalido('info kind 10019 exige exactamente un tag '
          'pubkey con la clave P2PK de la billetera');
    }
    final clave = _claveP2pk(pubkeys.single[1]);
    if (clave == null) {
      return _invalido('tag pubkey de 10019 debe ser hex64 x-only '
          '(o "02" + hex64 ya prefijada)');
    }
    if (clave == evento.pubkey) {
      return _invalido('tag pubkey de 10019 es la identidad Nostr '
          'del autor: la spec exige la clave exclusiva de la '
          'billetera NIP-60, nunca la principal');
    }
    return null;
  }

  // Kind 9321: el nutzap.
  final proofs = tags('proof');
  if (proofs.isEmpty) {
    return _invalido('nutzap kind 9321 sin tag proof: no lleva plata');
  }
  String? lock;
  final secretos = <String>{};
  final puntos = <String>{};
  for (final tag in proofs) {
    if (tag.length != 2) {
      return _invalido('tag proof debe ser ["proof", <proof JSON>]');
    }
    dynamic proof;
    try {
      proof = jsonDecodeAcotado(tag[1]);
    } catch (_) {
      proof = null;
    }
    final (lockProof, motivo) = _lockDeProof(proof);
    if (motivo != null) return motivo;
    if (lock == null) {
      lock = lockProof;
    } else if (lock != lockProof) {
      return _invalido('proofs lockeados a claves P2PK distintas: '
          'el destinatario solo puede cobrar los de su clave, '
          'mezclar locks infla el monto');
    }
    final mapa = proof as Map;
    if (!secretos.add(mapa['secret'] as String) ||
        !puntos.add(mapa['C'] as String)) {
      return _invalido('proof repetido en nutzap 9321: el mismo '
          'proof contado dos veces infla el monto');
    }
  }

  final us = tags('u');
  if (us.length != 1 ||
      us.single.length != 2 ||
      !_url(us.single[1], {'http', 'https'})) {
    return _invalido('nutzap kind 9321 exige exactamente un tag u '
        'con la URL http(s) del mint, tal cual figura en el 10019');
  }
  final ps = tags('p');
  if (ps.length != 1 ||
      ps.single.length != 2 ||
      !_hex64.hasMatch(ps.single[1])) {
    return _invalido('nutzap kind 9321 exige exactamente un tag p '
        'hex64 con el destinatario');
  }
  final units = tags('unit');
  if (units.length > 1 ||
      (units.isNotEmpty &&
          (units.single.length != 2 || !_unidad.hasMatch(units.single[1])))) {
    return _invalido('tag unit de nutzap debe ser a lo sumo uno, '
        '["unit", <token en minúscula>]; sin tag vale sat');
  }
  final es = tags('e');
  if (es.length > 1 ||
      (es.isNotEmpty &&
          (es.single.length < 2 ||
              es.single.length > 3 ||
              !_hex64.hasMatch(es.single[1]) ||
              (es.single.length == 3 &&
                  es.single[2].isNotEmpty &&
                  !_url(es.single[2], {'ws', 'wss'}))))) {
    return _invalido('tag e de nutzap debe ser a lo sumo uno, '
        '["e", <id hex64>, <hint ws(s)>?] del evento nutzapeado');
  }
  int? kindCoordenada;
  final as_ = tags('a');
  if (as_.length > 1) {
    return _invalido('tag a de nutzap debe ser a lo sumo uno');
  }
  if (as_.isNotEmpty) {
    final tag = as_.single;
    final partes = tag.length >= 2 ? tag[1].split(':') : const <String>[];
    final kind = partes.isNotEmpty && _kindCanonico.hasMatch(partes[0])
        ? int.parse(partes[0])
        : null;
    final direccionable = kind != null &&
        (kind == 0 ||
            kind == 3 ||
            (kind >= 10000 && kind < 20000) ||
            (kind >= 30000 && kind < 40000));
    if (tag.length < 2 ||
        tag.length > 3 ||
        partes.length < 3 ||
        !direccionable ||
        !_hex64.hasMatch(partes[1]) ||
        (tag.length == 3 &&
            tag[2].isNotEmpty &&
            !_url(tag[2], {'ws', 'wss'}))) {
      return _invalido('tag a de nutzap debe ser ["a", '
          '"<kind reemplazable/direccionable>:<pubkey hex64>:<d>", '
          '<hint ws(s)>?]');
    }
    kindCoordenada = kind;
  }
  final ks = tags('k');
  if (ks.length > 1 ||
      (ks.isNotEmpty &&
          (ks.single.length != 2 || !_kindCanonico.hasMatch(ks.single[1])))) {
    return _invalido('tag k de nutzap debe ser a lo sumo uno, '
        '["k", <kind nutzapeado>]');
  }
  if (ks.isNotEmpty && es.isEmpty && as_.isEmpty) {
    return _invalido('tag k de nutzap sin e ni a: no dice qué '
        'evento se nutzapea');
  }
  if (ks.isNotEmpty &&
      kindCoordenada != null &&
      int.parse(ks.single[1]) != kindCoordenada) {
    return _invalido('tag k "${ks.single[1]}" no coincide con el '
        'kind $kindCoordenada de la coordenada a nutzapeada');
  }
  return null;
}
