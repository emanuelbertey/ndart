/// NIP-85, parte relay: aserciones de confianza (Trusted
/// Assertions) y declaración de proveedores.
///
/// Un proveedor firma aserciones direccionables sobre un
/// sujeto: kind 30382 usuario (`d` = pubkey), 30383 evento
/// (`d` = id), 30384 evento direccionable (`d` = coordenada
/// `kind:pubkey:d`, kind 30000-39999) y 30385 identificador
/// externo NIP-73 (`d` = valor del tag `i`, con su tag `k`
/// de tipo). Los resultados van en tags de las tablas de la
/// spec por kind (rank 0-100, conteos, horas activas 0-24,
/// temas comunes `t` en 30382...); tags de resultado no
/// declarados pasan, porque proveedor y cliente pueden
/// acordar los suyos, pero un tag declarado en otro kind
/// (p. ej. `followers` en 30383) es forma inválida. El tag
/// de sujeto `p`/`e`/`a` (y el `i` en 30385) es opcional y,
/// si viene, tiene que ser el mismo valor que el `d`, con
/// hint de relay ws(s) opcional, como dice la spec. Una
/// aserción sin ningún tag de resultado no afirma nada y se
/// rechaza. El reemplazo por proveedor+kind+`d` ya lo
/// resuelve NIP-01/SQLite; si el proveedor usa una clave
/// por algoritmo es asunto suyo, el relay no puede saberlo.
///
/// Kind 10040 declara los proveedores preferidos del usuario:
/// cada tag `["&lt;kind>:&lt;tag>", &lt;pubkey del servicio>,
/// &lt;relay ws(s)>]` con kind 30382-30385 y tag de resultado
/// de ese kind (o propio, con forma de nombre de tag); el
/// mismo resultado puede tener varios proveedores. La lista
/// privada va cifrada NIP-44 en `content`: en texto plano se
/// rechaza, igual que en las listas NIP-51. Sin tags ni
/// content vale como retirar la declaración. Tags genéricos
/// sin `:` (alt, expiration, client...) pasan.
///
/// English: NIP-85, relay side: Trusted Assertions and
/// provider declarations.
///
/// A provider signs addressable assertions about a subject:
/// kind 30382 user (`d` = pubkey), 30383 event (`d` = id),
/// 30384 addressable event (`d` = coordinate
/// `kind:pubkey:d`, kind 30000-39999) and 30385 external
/// NIP-73 identifier (`d` = value of the `i` tag, with its
/// `k` type tag). Results go in tags from the spec tables
/// per kind (rank 0-100, counts, active hours 0-24, common
/// topics `t` in 30382, and so on); undeclared result tags
/// pass, because provider and client may agree on their own,
/// but a tag declared for another kind (for example
/// `followers` in 30383) is malformed. The subject tag
/// `p`/`e`/`a` (and `i` in 30385) is optional and, when
/// present, must carry the same value as `d`, with an
/// optional ws(s) relay hint, as the spec says. An assertion
/// with no result tag asserts nothing and is rejected.
/// Replacement by provider+kind+`d` is already handled by
/// NIP-01/SQLite; whether the provider uses one key per
/// algorithm is its own business, the relay cannot know.
///
/// Kind 10040 declares the user's preferred providers: each
/// tag is `["&lt;kind&gt;:&lt;tag&gt;", &lt;service pubkey&gt;,
/// &lt;ws(s) relay&gt;]` with kind 30382-30385 and a result
/// tag of that kind (or a custom one shaped like a tag
/// name); the same result may have several providers. The
/// private list goes NIP-44-encrypted in `content`: plain
/// text is rejected, as in NIP-51 lists. No tags and no
/// content counts as withdrawing the declaration. Generic
/// tags without `:` (alt, expiration, client, and so on)
/// pass.
library;

import 'contenido_externo.dart';
import 'evento.dart';
import 'hex.dart';
import 'nip44.dart';

/// Tags de resultado declarados por kind de aserción, con el
/// tope si la spec lo da (rank 0-100, horas 0-24); null = int
/// sin tope. `t` (temas comunes, solo 30382) es string y va
/// aparte: no es el hashtag de NIP-24.
const _resultados = <int, Map<String, int?>>{
  30382: {
    'followers': null,
    'rank': 100,
    'first_created_at': null,
    'post_cnt': null,
    'reply_cnt': null,
    'reactions_cnt': null,
    'zap_amt_recd': null,
    'zap_amt_sent': null,
    'zap_cnt_recd': null,
    'zap_cnt_sent': null,
    'zap_avg_amt_day_recd': null,
    'zap_avg_amt_day_sent': null,
    'reports_cnt_recd': null,
    'reports_cnt_sent': null,
    'active_hours_start': 24,
    'active_hours_end': 24,
  },
  30383: {
    'rank': 100,
    'comment_cnt': null,
    'quote_cnt': null,
    'repost_cnt': null,
    'reaction_cnt': null,
    'zap_cnt': null,
    'zap_amount': null,
  },
  30384: {
    'rank': 100,
    'comment_cnt': null,
    'quote_cnt': null,
    'repost_cnt': null,
    'reaction_cnt': null,
    'zap_cnt': null,
    'zap_amount': null,
  },
  30385: {
    'rank': 100,
    'comment_cnt': null,
    'reaction_cnt': null,
  },
};

final _enteroCanonico = RegExp(r'^(0|[1-9]\d*)$');
final _nombreTagPropio = RegExp(r'^[a-z][a-z0-9_]*$');

bool _esRelayWs(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !valor.contains(RegExp(r'\s'));
}

String _invalido(String detalle) => 'invalid: $detalle (NIP-85)';

/// ¿[nombre] es un resultado declarado en algún kind que no
/// es [kind]? (En 30382 también cuenta `t`.)
bool _declaradoEnOtro(int kind, String nombre) {
  for (final entrada in _resultados.entries) {
    if (entrada.key == kind) continue;
    if (entrada.value.containsKey(nombre)) return true;
  }
  return nombre == 't' && kind != 30382;
}

String? _motivoAsercion(Evento evento) {
  final kind = evento.kind;
  final ds = [
    for (final t in evento.tags)
      if (t.isNotEmpty && t[0] == 'd') t
  ];
  if (ds.length != 1 || ds.single.length != 2) {
    return _invalido('aserción kind $kind con un solo tag d '
        '["d", <sujeto>]');
  }
  final sujeto = ds.single[1];
  String? tipoExterno;
  switch (kind) {
    case 30382:
      if (!esHexMinuscula(sujeto, 64)) {
        return _invalido('d de 30382 debe ser la pubkey del '
            'usuario, hex de 64');
      }
    case 30383:
      if (!esHexMinuscula(sujeto, 64)) {
        return _invalido('d de 30383 debe ser el id del '
            'evento, hex de 64');
      }
    case 30384:
      final i1 = sujeto.indexOf(':');
      final i2 = i1 < 0 ? -1 : sujeto.indexOf(':', i1 + 1);
      final kindSujeto = i1 <= 0 ? null : int.tryParse(sujeto.substring(0, i1));
      if (i2 < 0 ||
          kindSujeto == null ||
          sujeto.substring(0, i1) != '$kindSujeto' ||
          kindSujeto < 30000 ||
          kindSujeto >= 40000 ||
          !esHexMinuscula(sujeto.substring(i1 + 1, i2), 64)) {
        return _invalido('d de 30384 debe ser coordenada '
            'direccionable kind:pubkey:d (kind 30000-39999)');
      }
    case 30385:
      tipoExterno = tipoContenidoExterno(sujeto);
      if (tipoExterno == null) {
        return _invalido('d de 30385 debe ser un identificador '
            'externo NIP-73 normalizado');
      }
  }

  // Tag de sujeto opcional: p/e/a (i en 30385) con el mismo
  // valor que el d y hint ws(s); ningún otro p/e/a/i.
  final letraSujeto = switch (kind) {
    30382 => 'p',
    30383 => 'e',
    30384 => 'a',
    _ => 'i',
  };
  var resultados = 0;
  final vistos = <String>{};
  final temas = <String>{};
  var kas = 0;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] == 'd') continue;
    final nombre = t[0];
    if (nombre == 'p' || nombre == 'e' || nombre == 'a' || nombre == 'i') {
      if (nombre != letraSujeto ||
          t.length < 2 ||
          t.length > 3 ||
          t[1] != sujeto ||
          !vistos.add(nombre)) {
        return _invalido('tag $nombre de la aserción debe ser '
            'el sujeto del d (["$letraSujeto", <sujeto>, '
            '<hint ws(s)>?]), una sola vez');
      }
      if (t.length == 3 && !_esRelayWs(t[2])) {
        return _invalido('hint del tag $nombre debe ser '
            'relay ws(s)');
      }
      continue;
    }
    if (nombre == 'k') {
      // Solo 30385 lleva k, el tipo NIP-73 del sujeto.
      kas++;
      if (kind != 30385 || t.length != 2 || t[1] != tipoExterno) {
        return _invalido('tag k solo en 30385 y con el tipo '
            'NIP-73 del sujeto ("$tipoExterno")');
      }
      continue;
    }
    if (nombre == 't' && kind == 30382) {
      if (t.length != 2 || t[1].trim().isEmpty || !temas.add(t[1])) {
        return _invalido('tema común t de 30382: '
            '["t", <tema no vacío>] sin repetir');
      }
      resultados++;
      continue;
    }
    final tabla = _resultados[kind]!;
    if (tabla.containsKey(nombre)) {
      if (!vistos.add(nombre) ||
          t.length != 2 ||
          !_enteroCanonico.hasMatch(t[1])) {
        return _invalido('resultado $nombre de $kind: '
            '["$nombre", <int>] una sola vez');
      }
      final valor = int.tryParse(t[1]);
      final tope = tabla[nombre];
      if (valor == null || (tope != null && valor > tope)) {
        return _invalido('resultado $nombre de $kind fuera '
            'de rango (0-$tope)');
      }
      resultados++;
      continue;
    }
    if (_declaradoEnOtro(kind, nombre)) {
      return _invalido('resultado $nombre no es de kind '
          '$kind según la tabla NIP-85');
    }
    // Tag propio del proveedor: pasa y cuenta como
    // resultado. Genérico conocido (alt, expiration,
    // client, content-warning, emoji, L/l de NIP-32...):
    // pasa pero no afirma nada por sí solo.
    if (!const {
      'alt',
      'expiration',
      'client',
      '-',
      'content-warning',
      'emoji',
      'L',
      'l',
    }.contains(nombre)) {
      resultados++;
    }
  }
  if (kind == 30385 && kas != 1) {
    return _invalido('aserción 30385 sin tag k con el tipo '
        'NIP-73 del sujeto ("$tipoExterno")');
  }
  if (resultados == 0) {
    return _invalido('aserción kind $kind sin ningún tag de '
        'resultado: no afirma nada');
  }
  return null;
}

String? _motivoProveedores(Evento evento) {
  if (evento.content.isNotEmpty && !esPayloadNip44Valido(evento.content)) {
    return _invalido('lista privada de proveedores 10040 en '
        'texto plano: va cifrada NIP-44 en content');
  }
  final vistos = <String>{};
  for (final t in evento.tags) {
    if (t.isEmpty || !t[0].contains(':')) continue;
    final corte = t[0].indexOf(':');
    final kind = int.tryParse(t[0].substring(0, corte));
    final nombre = t[0].substring(corte + 1);
    if (kind == null ||
        t[0].substring(0, corte) != '$kind' ||
        !_resultados.containsKey(kind) ||
        // rank/comment_cnt/etc. están en varias tablas: solo
        // es de otro kind si no está en la de este.
        (!_resultados[kind]!.containsKey(nombre) &&
            !(kind == 30382 && nombre == 't') &&
            (_declaradoEnOtro(kind, nombre) ||
                !_nombreTagPropio.hasMatch(nombre)))) {
      return _invalido('declaración "${t[0]}" debe ser '
          '"<kind 30382-30385>:<tag de resultado de ese kind>"');
    }
    if (t.length != 3 || !esHexMinuscula(t[1], 64) || !_esRelayWs(t[2])) {
      return _invalido('declaración "${t[0]}" debe ser '
          '["${t[0]}", <pubkey del servicio>, <relay ws(s)>]');
    }
    if (!vistos.add('${t[0]} ${t[1]} ${t[2]}')) {
      return _invalido('declaración "${t[0]}" repetida para '
          'el mismo proveedor y relay');
    }
  }
  return null;
}

/// null si el evento no es NIP-85 o está bien formado.
///
/// English: returns null when [evento] is not a NIP-85 event
/// (kinds 30382-30385 and 10040) or is well formed;
/// otherwise returns the rejection reason, starting with
/// `invalid:` and ending with `(NIP-85)`, ready to send back
/// to the publishing client.
String? invalidAssertionReason(Evento evento) {
  if (_resultados.containsKey(evento.kind)) {
    return _motivoAsercion(evento);
  }
  if (evento.kind == 10040) return _motivoProveedores(evento);
  return null;
}
