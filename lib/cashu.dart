/// NIP-60 billetera Cashu, parte relay: el estado de la
/// billetera vive en relays cifrado NIP-44 a la propia clave
/// del dueño, para seguirlo entre aplicaciones. El relay no
/// descifra nada ni valida proofs contra el mint (eso es del
/// cliente, apéndice de la spec): valida la forma para que un
/// estado en texto plano —la privkey de la billetera o los
/// proofs sin gastar, que son plata— no entre ni se difunda.
///
/// Kind 17375 (reemplazable, reemplazo genérico NIP-01): la
/// billetera. Adentro del cifrado van los tags `privkey` (clave
/// exclusiva de la billetera para P2PK/nutzaps, distinta de la
/// identidad Nostr) y uno o más `mint`. Esos tags son privados:
/// un `privkey` o `mint` público filtraría justamente lo que el
/// cifrado protege, así que fuera de ruteo (`-`/`nonce`/
/// `expiration`) no van tags públicos.
///
/// Kind 7375: proofs sin gastar de un mint (adentro: `mint`,
/// `unit`, `proofs` y `del` con los token-events destruidos al
/// crear este). Mismo criterio: sin tags públicos de ruteo
/// afuera. Al gastar, el cliente borra el 7375 con kind 5
/// (con tag `k` `7375`, MUST de la spec para filtrar la
/// transición; no se bloquea un borrado sin ese tag: impedir
/// borrar proofs gastados sería peor que perder el filtro) y
/// crea otro con el vuelto.
///
/// Kind 7376: historial de gasto opcional. Adentro cifrado van
/// `direction` in/out, `amount`, `unit` y los `e`
/// created/destroyed; los únicos tags públicos que la spec
/// deja son `e` con marca `redeemed` (nutzap cobrado, para que
/// el emisor sepa que se cobró), con hint ws(s) opcional, y el
/// `p` del emisor de ese nutzap (NIP-61; sin un `e` redeemed
/// que lo acompañe no va, filtraría el vínculo sin señalar
/// cobro). Un `e` público created/destroyed filtraría el
/// historial, se rechaza.
///
/// Kind 7374: quote de mint pendiente de cobro, content
/// NIP-44 con el quote-id. Tags públicos de la spec: un `mint`
/// http(s) y `expiration` NIP-40 (SHOULD 2 semanas: sin
/// expiración el quote queda para siempre; la forma y el
/// vencimiento del timestamp los aplica expiracion.dart).
///
/// Servir: como manda la spec, se pide por `authors`+`kinds`
/// sin AUTH —el contenido ya va cifrado a uno mismo y cualquier
/// relay lo guarda—, así que no hay portón de dueño como en
/// NIP-37/78; quien quiera más privacidad publica con tag `-`
/// (NIP-70) y solo entra autenticado.
library;

import 'evento.dart';
import 'nip44.dart';

const kindQuoteCashu = 7374;
const kindTokenCashu = 7375;
const kindHistorialCashu = 7376;
const kindBilleteraCashu = 17375;

const kindsCashu = {
  kindQuoteCashu,
  kindTokenCashu,
  kindHistorialCashu,
  kindBilleteraCashu,
};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _sinEspacios = RegExp(r'^\S+$');

/// Tags públicos de ruteo que no filtran estado de billetera.
const _ruteo = {'-', 'nonce', 'expiration'};

String _invalido(String detalle) => 'invalid: $detalle (NIP-60)';

bool _url(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      esquemas.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      _sinEspacios.hasMatch(valor);
}

/// null si no es un kind NIP-60 o si está bien formado; motivo
/// de rechazo si no.
String? motivoCashuInvalido(Evento evento) {
  if (!kindsCashu.contains(evento.kind)) return null;

  // El contenido es plata o la clave que la desbloquea: solo
  // entra como payload NIP-44 v2, nunca en texto plano.
  if (!esPayloadNip44Valido(evento.content)) {
    return _invalido('kind ${evento.kind} sin payload NIP-44 v2 '
        'válido en content: el estado de la billetera va '
        'cifrado a la propia clave');
  }

  switch (evento.kind) {
    case kindBilleteraCashu:
    case kindTokenCashu:
      for (final t in evento.tags) {
        if (t.isEmpty || _ruteo.contains(t[0])) continue;
        return _invalido('kind ${evento.kind} sin tags públicos: '
            'privkey/mint/proofs van cifrados en content, un tag '
            '"${t[0]}" los filtraría');
      }
      return null;
    case kindHistorialCashu:
      final vistos = <String>{};
      final emisores = <String>{};
      var redeemed = 0;
      for (final t in evento.tags) {
        if (t.isEmpty || _ruteo.contains(t[0])) continue;
        if (t[0] == 'p') {
          // NIP-61: p del emisor del nutzap cobrado.
          if (t.length < 2 ||
              t.length > 3 ||
              !_hex64.hasMatch(t[1]) ||
              (t.length == 3 &&
                  t[2].isNotEmpty &&
                  !_url(t[2], {'ws', 'wss'}))) {
            return _invalido('tag p público de historial 7376 debe '
                'ser ["p", <emisor hex64>, <hint ws(s)>?] del '
                'nutzap redeemed (NIP-61)');
          }
          if (!emisores.add(t[1])) {
            return _invalido('tag p repetido en historial 7376: ${t[1]}');
          }
          continue;
        }
        if (t[0] != 'e') {
          return _invalido('historial kind 7376 sin tags públicos '
              'salvo e redeemed y p del emisor: direction/amount/'
              'unit y los e created/destroyed van cifrados, un tag '
              '"${t[0]}" filtraría el historial');
        }
        if (t.length != 4 ||
            !_hex64.hasMatch(t[1]) ||
            (t[2].isNotEmpty && !_url(t[2], {'ws', 'wss'})) ||
            t[3] != 'redeemed') {
          return _invalido('tag e público de historial 7376 debe '
              'ser ["e", <id hex64>, <hint ws(s) o "">, "redeemed"]; '
              'created/destroyed van cifrados en content');
        }
        if (!vistos.add(t[1])) {
          return _invalido('tag e redeemed repetido en historial '
              '7376: ${t[1]}');
        }
        redeemed++;
      }
      if (emisores.isNotEmpty && redeemed == 0) {
        return _invalido('tag p en historial 7376 sin e redeemed: '
            'el p es el emisor del nutzap cobrado (NIP-61), sin '
            'cobro señalado filtra el vínculo');
      }
      return null;
    case kindQuoteCashu:
      final mints = [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == 'mint') t
      ];
      if (mints.length != 1 ||
          mints.single.length != 2 ||
          !_url(mints.single[1], {'http', 'https'})) {
        return _invalido('quote kind 7374 exige exactamente un '
            'tag mint con la URL http(s) del mint');
      }
      final expiraciones = [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == 'expiration') t
      ];
      if (expiraciones.length != 1) {
        return _invalido('quote kind 7374 exige un tag '
            'expiration (NIP-40, 2 semanas en la spec) para que '
            'el quote vencido se purgue solo');
      }
      for (final t in evento.tags) {
        if (t.isEmpty || _ruteo.contains(t[0]) || t[0] == 'mint') {
          continue;
        }
        return _invalido('quote kind 7374 solo lleva tags mint y '
            'expiration públicos: el quote-id va cifrado, un tag '
            '"${t[0]}" lo filtraría');
      }
      return null;
    default:
      return null;
  }
}
