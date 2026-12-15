/// NIP-CD comandos slash, parte relay + librería de
/// ejecutor: un servicio publica su definición direccionable
/// kind 31992 (`d`, `command` sin `/`, `title`,
/// `description`, `arg` ordenados y alcances `s`), el
/// usuario guarda los instalados en la lista NIP-51 kind
/// 10992 (ítems `a` a definiciones 31992) y la invocación
/// es texto plano al principio del `content` de cualquier
/// evento, sin tags: el relay la guarda/difunde como
/// cualquier evento y NO ejecuta nada (ejecutar es del
/// servicio dueño de la definición; un cliente sin soporte
/// manda el texto igual). Acá se valida la forma de
/// 31992/10992 y, para el ejecutor, se parsea la invocación
/// contra una definición (calificador `@nostr:npub…` o
/// pelado, argumentos tipados, `text` consume el resto) y
/// se comprueba el alcance (`kind:`/`relay:`/`author:`/
/// `tag:` combinan como filtro: mismo tipo = alternativas,
/// tipos distintos = todos, ausente = sin restricción).
///
/// NIP-CD slash commands, relay side plus executor
/// library: a service publishes its addressable kind
/// 31992 definition (`d`, `command` without `/`, `title`,
/// `description`, ordered `arg` tags and `s` scopes), the
/// user keeps installed commands in the NIP-51 kind 10992
/// list (`a` items pointing at 31992 definitions), and an
/// invocation is plain text at the start of the `content`
/// of any event, with no tags: the relay stores and
/// broadcasts it like any other event and executes
/// nothing (running the command is up to the service that
/// owns the definition; a client without support still
/// sends the text as-is). This module validates the shape
/// of 31992/10992 and, for the executor, parses an
/// invocation against a definition (a `@nostr:npub...`
/// qualifier or a bare one, typed arguments, `text`
/// consuming the rest) and checks the scope (`kind:`,
/// `relay:`, `author:` and `tag:` combine like a filter:
/// same type means alternatives, different types must all
/// match, and an absent type means no restriction).
library;

import 'evento.dart';
import 'nip19.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _sinBlancos = RegExp(r'^\S+$');
const _tiposArg = {
  'pubkey',
  'event',
  'address',
  'relay',
  'number',
  'bool',
  'enum',
  'word',
  'text',
};
const _bool = {'true', 'false', 'yes', 'no', '1', '0', 't', 'f', 'y', 'n'};

bool _urlWsValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !valor.contains(RegExp(r'\s'));
}

/// Un alcance `s` bien formado: `kind:<0-65535>`,
/// `relay:<ws(s)://…>`, `author:<hex64>`, `tag:<nombre>` o
/// `tag:<nombre>:<valor>` (el valor puede llevar `:`).
bool _alcanceValido(String valor) {
  final corte = valor.indexOf(':');
  if (corte <= 0) return false;
  final tipo = valor.substring(0, corte);
  final resto = valor.substring(corte + 1);
  switch (tipo) {
    case 'kind':
      final kind = int.tryParse(resto);
      return kind != null && kind >= 0 && kind <= 65535 && resto == '$kind';
    case 'relay':
      return _urlWsValida(resto);
    case 'author':
      return _hex64.hasMatch(resto);
    case 'tag':
      final corte2 = resto.indexOf(':');
      final nombre = corte2 < 0 ? resto : resto.substring(0, corte2);
      if (!_sinBlancos.hasMatch(nombre)) return false;
      // Con valor: no vacío (tag:h: a secas no acota nada).
      return corte2 < 0 || resto.substring(corte2 + 1).isNotEmpty;
    default:
      return false;
  }
}

/// null si no es definición/lista NIP-CD o si está bien
/// formada; motivo de rechazo si no.
///
/// Validates the shape of a NIP-CD definition (kind
/// 31992) or installed-commands list (kind 10992).
/// Returns `null` when the event is neither of those
/// kinds or when it is well formed, and a rejection
/// reason otherwise. A 10992 list may only point, without
/// repeats, at 31992 coordinates with a non-empty `d`
/// and an optional `ws`/`wss` relay hint; an empty list
/// uninstalls everything. A 31992 definition needs one
/// non-empty `d`, `command`, `title` and `description`
/// (the command has no leading `/`, whitespace or `@`),
/// ordered `arg` tags (required first, at most one
/// optional non-text argument, a single `text` argument
/// last, options only for `enum`) and well-formed,
/// non-repeated `s` scopes.
String? motivoComandoSlashInvalido(Evento evento) {
  if (evento.kind != 31992 && evento.kind != 10992) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-CD)';

  if (evento.kind == 10992) {
    // Instalados: la forma de ítem `a` ya la valida NIP-51;
    // acá se cierra lo propio de CD: cada `a` apunta a una
    // definición 31992 con `d` no vacío, hint ws(s) opcional
    // y sin repetir. Lista vacía = desinstalar todos.
    final vistos = <String>{};
    for (final tag in tags('a')) {
      if (tag.length < 2 || tag.length > 3) {
        return invalido('ítem a de 10992 debe ser '
            '[a, coordenada, relay?]');
      }
      final partes = tag[1].split(':');
      if (partes.length < 3 ||
          partes[0] != '31992' ||
          !_hex64.hasMatch(partes[1]) ||
          partes.sublist(2).join(':').isEmpty) {
        return invalido('ítem a de 10992 debe apuntar a '
            '31992:<pubkey>:<d>');
      }
      if (tag.length == 3 && !_urlWsValida(tag[2])) {
        return invalido('hint de ítem a en 10992 debe ser '
            'URL ws(s)');
      }
      if (!vistos.add(tag[1])) {
        return invalido('comando instalado repetido en 10992');
      }
    }
    return null;
  }

  // Definición 31992 direccionable: `d` único no vacío.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
    return invalido('definición 31992 exige un tag d no vacío');
  }
  for (final nombre in ['command', 'title', 'description']) {
    final encontrados = tags(nombre);
    if (encontrados.length != 1 ||
        encontrados.single.length != 2 ||
        encontrados.single[1].trim().isEmpty) {
      return invalido('definición 31992 exige un tag $nombre no vacío');
    }
  }
  // El disparador va sin `/` y sin blancos ni `@`: la
  // invocación se corta en el primer blanco y en el `@`
  // del calificador, así que con eso nunca matchearía.
  final comando = tags('command').single[1];
  if (comando.startsWith('/') || comando.contains(RegExp(r'[\s@]'))) {
    return invalido('command de 31992 va sin / inicial, '
        'sin blancos ni @');
  }

  // Argumentos posicionales: requeridos primero, a lo sumo
  // un opcional que no sea texto y un solo `text`, último
  // (consume el resto de la invocación).
  final nombres = <String>{};
  var vioOpcional = false;
  var opcionalesNoTexto = 0;
  final args = tags('arg');
  for (var i = 0; i < args.length; i++) {
    final tag = args[i];
    if (tag.length < 5) {
      return invalido('arg de 31992 debe ser '
          '[arg, nombre, tipo, required|optional, etiqueta, '
          'opciones…]');
    }
    final [_, nombre, tipo, exigencia, etiqueta, ..._] = tag;
    if (!_sinBlancos.hasMatch(nombre) || !nombres.add(nombre)) {
      return invalido('nombre de arg repetido o con blancos '
          'en 31992: $nombre');
    }
    if (!_tiposArg.contains(tipo)) {
      return invalido('tipo de arg desconocido en 31992: $tipo');
    }
    if (exigencia != 'required' && exigencia != 'optional') {
      return invalido('arg de 31992 debe ser required u '
          'optional: $nombre');
    }
    if (etiqueta.trim().isEmpty) {
      return invalido('arg de 31992 sin etiqueta: $nombre');
    }
    final opciones = tag.sublist(5);
    if (tipo == 'enum') {
      if (opciones.isEmpty ||
          opciones.any((o) => !_sinBlancos.hasMatch(o)) ||
          opciones.toSet().length != opciones.length) {
        return invalido('arg enum de 31992 exige opciones '
            'sin blancos ni repetir: $nombre');
      }
    } else if (opciones.isNotEmpty) {
      return invalido('solo un arg enum lleva opciones en '
          '31992: $nombre');
    }
    if (tipo == 'text' && i != args.length - 1) {
      return invalido('arg text de 31992 va último: $nombre');
    }
    if (exigencia == 'optional') {
      vioOpcional = true;
      if (tipo != 'text' && ++opcionalesNoTexto > 1) {
        return invalido('a lo sumo un arg opcional no-texto '
            'en 31992');
      }
    } else if (vioOpcional) {
      return invalido('arg required después de uno optional '
          'en 31992: $nombre');
    }
  }

  final alcances = <String>{};
  for (final tag in tags('s')) {
    if (tag.length != 2 || !_alcanceValido(tag[1])) {
      return invalido('alcance s inválido en 31992: '
          '${tag.length > 1 ? tag[1] : ''}');
    }
    if (!alcances.add(tag[1])) {
      return invalido('alcance s repetido en 31992: ${tag[1]}');
    }
  }
  return null;
}

/// Un argumento declarado en una definición 31992.
///
/// One argument declared in a kind 31992 definition,
/// mirroring a single `arg` tag: `[arg, name, type,
/// required|optional, label, options...]`.
class ArgumentoSlash {
  /// Creates an argument declaration; [opciones] is only
  /// used by `enum` arguments.
  const ArgumentoSlash(this.nombre, this.tipo, this.requerido, this.etiqueta,
      [this.opciones = const []]);

  /// Argument name, unique within the definition and
  /// without whitespace; invocation values are keyed by it.
  final String nombre;

  /// Argument type: `pubkey`, `event`, `address`,
  /// `relay`, `number`, `bool`, `enum`, `word` or `text`.
  final String tipo;

  /// Whether the invocation must supply this argument.
  final bool requerido;

  /// Human-readable label shown by clients.
  final String etiqueta;

  /// Allowed values for an `enum` argument; empty for
  /// every other type.
  final List<String> opciones;
}

/// Definición 31992 parseada, lista para matchear
/// invocaciones. Se construye de un evento ya validado.
///
/// A parsed kind 31992 definition, ready to match
/// invocations against. Build it from an event that
/// already passed [motivoComandoSlashInvalido], with
/// [DefinicionSlash.desdeEvento].
class DefinicionSlash {
  /// Creates a definition from its already-parsed parts.
  const DefinicionSlash(
      this.autor, this.comando, this.argumentos, this.alcances);

  /// Pubkey of the service that owns the command, as
  /// lowercase hex; the `@nostr:npub...` qualifier of an
  /// invocation must point at this key.
  final String autor;

  /// Command trigger without the leading `/` (for
  /// example `ban`, invoked as `/ban ...`).
  final String comando;

  /// Declared arguments, in invocation order.
  final List<ArgumentoSlash> argumentos;

  /// Raw `s` scope values (`kind:...`, `relay:...`,
  /// `author:...`, `tag:...`), checked by
  /// [alcanceSlashIncluye].
  final List<String> alcances;

  /// Parses a validated kind 31992 [evento] into a
  /// definition: author from the event pubkey, trigger
  /// from the `command` tag, arguments from the `arg`
  /// tags in order and scopes from the `s` tags.
  factory DefinicionSlash.desdeEvento(Evento evento) {
    String unico(String nombre) =>
        evento.tags.firstWhere((t) => t.isNotEmpty && t[0] == nombre)[1];
    return DefinicionSlash(
      evento.pubkey,
      unico('command'),
      [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == 'arg')
            ArgumentoSlash(t[1], t[2], t[3] == 'required', t[4], t.sublist(5)),
      ],
      [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == 's') t[1],
      ],
    );
  }
}

/// ¿El alcance de la definición incluye a este evento?
/// [urlRelay] es el relay donde escucha el ejecutor; si la
/// definición acota por `relay:` y no se sabe cuál es, no
/// incluye (el ejecutor solo escucha en esa URL).
///
/// Whether the definition's scope includes [evento].
/// Scopes combine like a filter: values of the same type
/// (and, for `tag:`, of the same tag name) are
/// alternatives, while different types must all match;
/// a type with no scope value imposes no restriction.
/// [urlRelay] is the relay the executor listens on; if
/// the definition is scoped by `relay:` and that URL is
/// unknown, the event is not included, since the
/// executor only listens at that URL.
bool alcanceSlashIncluye(DefinicionSlash definicion, Evento evento,
    {String? urlRelay}) {
  final porTipo = <String, List<String>>{};
  for (final alcance in definicion.alcances) {
    final corte = alcance.indexOf(':');
    final tipo = alcance.substring(0, corte);
    final resto = alcance.substring(corte + 1);
    // Los tag: se agrupan por nombre de tag, no todos juntos.
    final clave = tipo == 'tag' ? 'tag:${resto.split(':').first}' : tipo;
    porTipo.putIfAbsent(clave, () => []).add(resto);
  }
  for (final entrada in porTipo.entries) {
    final valores = entrada.value;
    final ok = switch (entrada.key) {
      'kind' => valores.contains('${evento.kind}'),
      'author' => valores.contains(evento.pubkey),
      'relay' => urlRelay != null && valores.contains(urlRelay),
      _ => valores.any((resto) {
          final corte = resto.indexOf(':');
          final nombre = corte < 0 ? resto : resto.substring(0, corte);
          final valor = corte < 0 ? null : resto.substring(corte + 1);
          return evento.tags.any((t) =>
              t.length >= 2 &&
              t[0] == nombre &&
              (valor == null ? t[1].isNotEmpty : t[1] == valor));
        }),
    };
    if (!ok) return false;
  }
  return true;
}

bool _valorArgValido(ArgumentoSlash arg, String valor) {
  bool entidad(Set<String> tipos) {
    final pelado = valor.startsWith('nostr:') ? valor.substring(6) : valor;
    try {
      return tipos.contains(decodificarNip19(pelado).tipo);
    } catch (_) {
      return false;
    }
  }

  return switch (arg.tipo) {
    'pubkey' => _hex64.hasMatch(valor) || entidad({'npub', 'nprofile'}),
    'event' => _hex64.hasMatch(valor) || entidad({'note', 'nevent'}),
    'address' => entidad({'naddr'}),
    'relay' => _urlWsValida(valor),
    'number' => RegExp(r'^[0-9]+$').hasMatch(valor),
    'bool' => _bool.contains(valor),
    'enum' => arg.opciones.contains(valor),
    _ => _sinBlancos.hasMatch(valor), // word
  };
}

/// Invocación parseada contra una definición: valores por
/// nombre de argumento (el `text`, si vino, va en su
/// nombre con el resto verbatim). Null si el content no es
/// una invocación de esta definición: no empieza en el
/// índice 0 con `/<comando>`, el calificador apunta a otro
/// ejecutor, falta un requerido, un valor no es de su tipo
/// o sobran tokens. Eso es texto común, no un error.
///
/// Parses [evento]'s content as an invocation of
/// [definicion], returning the argument values keyed by
/// argument name (a `text` argument, when present, holds
/// the rest of the content verbatim). Returns `null`
/// when the content is not an invocation of this
/// definition: it does not start at index 0 with
/// `/` followed by the command, the qualifier points at
/// another executor, a required argument is missing, a
/// value does not match its declared type, or extra
/// tokens remain. That is ordinary text, not an error.
/// The qualifier may be `@nostr:npub...` or a bare
/// `@npub...`, and typed values accept the NIP-19 forms
/// for their type (`npub`/`nprofile`, `note`/`nevent`,
/// `naddr`), with an optional `nostr:` prefix.
Map<String, String>? invocacionSlash(
    DefinicionSlash definicion, Evento evento) {
  final content = evento.content;
  final prefijo = '/${definicion.comando}';
  if (!content.startsWith(prefijo)) return null;
  var resto = content.substring(prefijo.length);

  if (resto.startsWith('@')) {
    // Calificador: @nostr:npub… o @npub… pelado; termina
    // donde termina el alfabeto bech32.
    var token = resto.substring(1);
    if (token.startsWith('nostr:')) token = token.substring(6);
    final fin = token.indexOf(RegExp(r'[^a-z0-9]'));
    final npub = fin < 0 ? token : token.substring(0, fin);
    try {
      final entidad = decodificarNip19(npub);
      if (entidad.tipo != 'npub' || entidad.especial != definicion.autor) {
        return null;
      }
    } catch (_) {
      return null;
    }
    resto = resto.substring(resto.length - (token.length - npub.length));
  }
  if (resto.isNotEmpty && !resto.startsWith(RegExp(r'\s'))) {
    return null; // /banana no invoca /ban
  }
  resto = resto.replaceFirst(RegExp(r'^\s+'), '');

  final valores = <String, String>{};
  for (final arg in definicion.argumentos) {
    if (arg.tipo == 'text') {
      if (resto.isEmpty) {
        if (arg.requerido) return null;
      } else {
        valores[arg.nombre] = resto;
      }
      resto = '';
      break;
    }
    if (resto.isEmpty) {
      if (arg.requerido) return null;
      continue;
    }
    final corte = resto.indexOf(RegExp(r'\s'));
    final token = corte < 0 ? resto : resto.substring(0, corte);
    if (!_valorArgValido(arg, token)) return null;
    valores[arg.nombre] = token;
    resto = corte < 0
        ? ''
        : resto.substring(corte).replaceFirst(RegExp(r'^\s+'), '');
  }
  // Tokens de más sin arg text que los consuma: no parsea.
  if (resto.isNotEmpty) return null;
  return valores;
}
