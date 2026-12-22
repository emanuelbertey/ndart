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

import 'event.dart';
import 'nip19.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _noWhitespace = RegExp(r'^\S+$');
const _argTypes = {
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

bool _isValidWsUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

/// A well-formed `s` scope: `kind:<0-65535>`,
/// `relay:<ws(s)://...>`, `author:<hex64>`, `tag:<name>` or
/// `tag:<name>:<value>` (the value may contain `:`).
bool _isValidScope(String value) {
  final cut = value.indexOf(':');
  if (cut <= 0) return false;
  final type = value.substring(0, cut);
  final rest = value.substring(cut + 1);
  switch (type) {
    case 'kind':
      final kind = int.tryParse(rest);
      return kind != null && kind >= 0 && kind <= 65535 && rest == '$kind';
    case 'relay':
      return _isValidWsUrl(rest);
    case 'author':
      return _hex64.hasMatch(rest);
    case 'tag':
      final colon = rest.indexOf(':');
      final name = colon < 0 ? rest : rest.substring(0, colon);
      if (!_noWhitespace.hasMatch(name)) return false;
      // With a value: non-empty (a bare tag:h: bounds nothing).
      return colon < 0 || rest.substring(colon + 1).isNotEmpty;
    default:
      return false;
  }
}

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
String? invalidSlashCommandReason(Event event) {
  if (event.kind != 31992 && event.kind != 10992) return null;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-CD)';

  if (event.kind == 10992) {
    // Installed commands: NIP-51 already validates the `a`
    // item shape; here the CD-specific part is closed: each
    // `a` points at a 31992 definition with a non-empty `d`,
    // an optional ws(s) hint, and no repeats. An empty list
    // uninstalls everything.
    final seen = <String>{};
    for (final tag in tags('a')) {
      if (tag.length < 2 || tag.length > 3) {
        return invalid(
          'ítem a de 10992 debe ser '
          '[a, coordenada, relay?]',
        );
      }
      final parts = tag[1].split(':');
      if (parts.length < 3 ||
          parts[0] != '31992' ||
          !_hex64.hasMatch(parts[1]) ||
          parts.sublist(2).join(':').isEmpty) {
        return invalid(
          'ítem a de 10992 debe apuntar a '
          '31992:<pubkey>:<d>',
        );
      }
      if (tag.length == 3 && !_isValidWsUrl(tag[2])) {
        return invalid(
          'hint de ítem a en 10992 debe ser '
          'URL ws(s)',
        );
      }
      if (!seen.add(tag[1])) {
        return invalid('comando instalado repetido en 10992');
      }
    }
    return null;
  }

  // Addressable 31992 definition: a single non-empty `d`.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
    return invalid('definición 31992 exige un tag d no vacío');
  }
  for (final name in ['command', 'title', 'description']) {
    final found = tags(name);
    if (found.length != 1 ||
        found.single.length != 2 ||
        found.single[1].trim().isEmpty) {
      return invalid('definición 31992 exige un tag $name no vacío');
    }
  }
  // The trigger has no `/`, whitespace or `@`: an
  // invocation is cut at the first whitespace and at the
  // qualifier `@`, so it would never match with those.
  final command = tags('command').single[1];
  if (command.startsWith('/') || command.contains(RegExp(r'[\s@]'))) {
    return invalid(
      'command de 31992 va sin / inicial, '
      'sin blancos ni @',
    );
  }

  // Positional arguments: required first, at most one
  // optional non-text argument, and a single `text` last
  // (it consumes the rest of the invocation).
  final names = <String>{};
  var sawOptional = false;
  var optionalNonText = 0;
  final args = tags('arg');
  for (var i = 0; i < args.length; i++) {
    final tag = args[i];
    if (tag.length < 5) {
      return invalid(
        'arg de 31992 debe ser '
        '[arg, nombre, tipo, required|optional, etiqueta, '
        'opciones…]',
      );
    }
    final [_, name, type, requirement, label, ..._] = tag;
    if (!_noWhitespace.hasMatch(name) || !names.add(name)) {
      return invalid(
        'nombre de arg repetido o con blancos '
        'en 31992: $name',
      );
    }
    if (!_argTypes.contains(type)) {
      return invalid('tipo de arg desconocido en 31992: $type');
    }
    if (requirement != 'required' && requirement != 'optional') {
      return invalid(
        'arg de 31992 debe ser required u '
        'optional: $name',
      );
    }
    if (label.trim().isEmpty) {
      return invalid('arg de 31992 sin etiqueta: $name');
    }
    final options = tag.sublist(5);
    if (type == 'enum') {
      if (options.isEmpty ||
          options.any((o) => !_noWhitespace.hasMatch(o)) ||
          options.toSet().length != options.length) {
        return invalid(
          'arg enum de 31992 exige opciones '
          'sin blancos ni repetir: $name',
        );
      }
    } else if (options.isNotEmpty) {
      return invalid(
        'solo un arg enum lleva opciones en '
        '31992: $name',
      );
    }
    if (type == 'text' && i != args.length - 1) {
      return invalid('arg text de 31992 va último: $name');
    }
    if (requirement == 'optional') {
      sawOptional = true;
      if (type != 'text' && ++optionalNonText > 1) {
        return invalid(
          'a lo sumo un arg opcional no-texto '
          'en 31992',
        );
      }
    } else if (sawOptional) {
      return invalid(
        'arg required después de uno optional '
        'en 31992: $name',
      );
    }
  }

  final scopes = <String>{};
  for (final tag in tags('s')) {
    if (tag.length != 2 || !_isValidScope(tag[1])) {
      return invalid(
        'alcance s inválido en 31992: '
        '${tag.length > 1 ? tag[1] : ''}',
      );
    }
    if (!scopes.add(tag[1])) {
      return invalid('alcance s repetido en 31992: ${tag[1]}');
    }
  }
  return null;
}

/// One argument declared in a kind 31992 definition,
/// mirroring a single `arg` tag: `[arg, name, type,
/// required|optional, label, options...]`.
class SlashArgument {
  /// Creates an argument declaration; [options] is only
  /// used by `enum` arguments.
  const SlashArgument(
    this.name,
    this.type,
    this.required,
    this.label, [
    this.options = const [],
  ]);

  /// Argument name, unique within the definition and
  /// without whitespace; invocation values are keyed by it.
  final String name;

  /// Argument type: `pubkey`, `event`, `address`,
  /// `relay`, `number`, `bool`, `enum`, `word` or `text`.
  final String type;

  /// Whether the invocation must supply this argument.
  final bool required;

  /// Human-readable label shown by clients.
  final String label;

  /// Allowed values for an `enum` argument; empty for
  /// every other type.
  final List<String> options;
}

/// A parsed kind 31992 definition, ready to match
/// invocations against. Build it from an event that
/// already passed [invalidSlashCommandReason], with
/// [SlashDefinition.fromEvent].
class SlashDefinition {
  /// Creates a definition from its already-parsed parts.
  const SlashDefinition(this.author, this.command, this.arguments, this.scopes);

  /// Pubkey of the service that owns the command, as
  /// lowercase hex; the `@nostr:npub...` qualifier of an
  /// invocation must point at this key.
  final String author;

  /// Command trigger without the leading `/` (for
  /// example `ban`, invoked as `/ban ...`).
  final String command;

  /// Declared arguments, in invocation order.
  final List<SlashArgument> arguments;

  /// Raw `s` scope values (`kind:...`, `relay:...`,
  /// `author:...`, `tag:...`), checked by
  /// [slashScopeIncludes].
  final List<String> scopes;

  /// Parses a validated kind 31992 [event] into a
  /// definition: author from the event pubkey, trigger
  /// from the `command` tag, arguments from the `arg`
  /// tags in order and scopes from the `s` tags.
  factory SlashDefinition.fromEvent(Event event) {
    String single(String name) =>
        event.tags.firstWhere((t) => t.isNotEmpty && t[0] == name)[1];
    return SlashDefinition(
      event.pubkey,
      single('command'),
      [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == 'arg')
            SlashArgument(t[1], t[2], t[3] == 'required', t[4], t.sublist(5)),
      ],
      [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == 's') t[1],
      ],
    );
  }
}

/// Whether the definition's scope includes [event].
/// Scopes combine like a filter: values of the same type
/// (and, for `tag:`, of the same tag name) are
/// alternatives, while different types must all match;
/// a type with no scope value imposes no restriction.
/// [relayUrl] is the relay the executor listens on; if
/// the definition is scoped by `relay:` and that URL is
/// unknown, the event is not included, since the
/// executor only listens at that URL.
bool slashScopeIncludes(
  SlashDefinition definition,
  Event event, {
  String? relayUrl,
}) {
  final byType = <String, List<String>>{};
  for (final scope in definition.scopes) {
    final cut = scope.indexOf(':');
    final type = scope.substring(0, cut);
    final rest = scope.substring(cut + 1);
    // tag: scopes group by tag name, not all together.
    final key = type == 'tag' ? 'tag:${rest.split(':').first}' : type;
    byType.putIfAbsent(key, () => []).add(rest);
  }
  for (final entry in byType.entries) {
    final values = entry.value;
    final ok = switch (entry.key) {
      'kind' => values.contains('${event.kind}'),
      'author' => values.contains(event.pubkey),
      'relay' => relayUrl != null && values.contains(relayUrl),
      _ => values.any((rest) {
        final cut = rest.indexOf(':');
        final name = cut < 0 ? rest : rest.substring(0, cut);
        final value = cut < 0 ? null : rest.substring(cut + 1);
        return event.tags.any(
          (t) =>
              t.length >= 2 &&
              t[0] == name &&
              (value == null ? t[1].isNotEmpty : t[1] == value),
        );
      }),
    };
    if (!ok) return false;
  }
  return true;
}

bool _isValidArgValue(SlashArgument arg, String value) {
  bool entity(Set<String> types) {
    final bare = value.startsWith('nostr:') ? value.substring(6) : value;
    try {
      return types.contains(decodeNip19(bare).type);
    } catch (_) {
      return false;
    }
  }

  return switch (arg.type) {
    'pubkey' => _hex64.hasMatch(value) || entity({'npub', 'nprofile'}),
    'event' => _hex64.hasMatch(value) || entity({'note', 'nevent'}),
    'address' => entity({'naddr'}),
    'relay' => _isValidWsUrl(value),
    'number' => RegExp(r'^[0-9]+$').hasMatch(value),
    'bool' => _bool.contains(value),
    'enum' => arg.options.contains(value),
    _ => _noWhitespace.hasMatch(value), // word
  };
}

/// Parses [event]'s content as an invocation of
/// [definition], returning the argument values keyed by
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
Map<String, String>? slashInvocation(SlashDefinition definition, Event event) {
  final content = event.content;
  final prefix = '/${definition.command}';
  if (!content.startsWith(prefix)) return null;
  var rest = content.substring(prefix.length);

  if (rest.startsWith('@')) {
    // Qualifier: @nostr:npub... or a bare @npub...; it ends
    // where the bech32 alphabet ends.
    var token = rest.substring(1);
    if (token.startsWith('nostr:')) token = token.substring(6);
    final end = token.indexOf(RegExp(r'[^a-z0-9]'));
    final npub = end < 0 ? token : token.substring(0, end);
    try {
      final entity = decodeNip19(npub);
      if (entity.type != 'npub' || entity.special != definition.author) {
        return null;
      }
    } catch (_) {
      return null;
    }
    rest = rest.substring(rest.length - (token.length - npub.length));
  }
  if (rest.isNotEmpty && !rest.startsWith(RegExp(r'\s'))) {
    return null; // /banana does not invoke /ban
  }
  rest = rest.replaceFirst(RegExp(r'^\s+'), '');

  final values = <String, String>{};
  for (final arg in definition.arguments) {
    if (arg.type == 'text') {
      if (rest.isEmpty) {
        if (arg.required) return null;
      } else {
        values[arg.name] = rest;
      }
      rest = '';
      break;
    }
    if (rest.isEmpty) {
      if (arg.required) return null;
      continue;
    }
    final cut = rest.indexOf(RegExp(r'\s'));
    final token = cut < 0 ? rest : rest.substring(0, cut);
    if (!_isValidArgValue(arg, token)) return null;
    values[arg.name] = token;
    rest = cut < 0 ? '' : rest.substring(cut).replaceFirst(RegExp(r'^\s+'), '');
  }
  // Extra tokens with no text arg to consume them: no parse.
  if (rest.isNotEmpty) return null;
  return values;
}
