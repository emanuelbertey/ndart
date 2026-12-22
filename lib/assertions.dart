/// NIP-85, relay side: Trusted Assertions and provider
/// declarations.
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

import 'external_content.dart';
import 'event.dart';
import 'hex.dart';
import 'nip44.dart';

/// Result tags declared per assertion kind, with the cap
/// when the spec gives one (rank 0-100, hours 0-24);
/// null = int with no cap. `t` (common topics, 30382 only)
/// is a string and goes separately: it is not the NIP-24
/// hashtag.
const _results = <int, Map<String, int?>>{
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
  30385: {'rank': 100, 'comment_cnt': null, 'reaction_cnt': null},
};

final _canonicalInteger = RegExp(r'^(0|[1-9]\d*)$');
final _customTagName = RegExp(r'^[a-z][a-z0-9_]*$');

bool _isWsRelay(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

String _invalid(String detail) => 'invalid: $detail (NIP-85)';

/// Is [name] a result declared for some kind other than
/// [kind]? (In 30382, `t` also counts.)
bool _declaredInAnother(int kind, String name) {
  for (final entry in _results.entries) {
    if (entry.key == kind) continue;
    if (entry.value.containsKey(name)) return true;
  }
  return name == 't' && kind != 30382;
}

String? _assertionReason(Event event) {
  final kind = event.kind;
  final ds = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'd') t,
  ];
  if (ds.length != 1 || ds.single.length != 2) {
    return _invalid(
      'aserción kind $kind con un solo tag d '
      '["d", <sujeto>]',
    );
  }
  final subject = ds.single[1];
  String? externalType;
  switch (kind) {
    case 30382:
      if (!isLowercaseHex(subject, 64)) {
        return _invalid(
          'd de 30382 debe ser la pubkey del '
          'usuario, hex de 64',
        );
      }
    case 30383:
      if (!isLowercaseHex(subject, 64)) {
        return _invalid(
          'd de 30383 debe ser el id del '
          'evento, hex de 64',
        );
      }
    case 30384:
      final i1 = subject.indexOf(':');
      final i2 = i1 < 0 ? -1 : subject.indexOf(':', i1 + 1);
      final subjectKind = i1 <= 0
          ? null
          : int.tryParse(subject.substring(0, i1));
      if (i2 < 0 ||
          subjectKind == null ||
          subject.substring(0, i1) != '$subjectKind' ||
          subjectKind < 30000 ||
          subjectKind >= 40000 ||
          !isLowercaseHex(subject.substring(i1 + 1, i2), 64)) {
        return _invalid(
          'd de 30384 debe ser coordenada '
          'direccionable kind:pubkey:d (kind 30000-39999)',
        );
      }
    case 30385:
      externalType = externalContentType(subject);
      if (externalType == null) {
        return _invalid(
          'd de 30385 debe ser un identificador '
          'externo NIP-73 normalizado',
        );
      }
  }

  // Optional subject tag: p/e/a (i in 30385) with the same
  // value as `d` and a ws(s) hint; no other p/e/a/i.
  final subjectLetter = switch (kind) {
    30382 => 'p',
    30383 => 'e',
    30384 => 'a',
    _ => 'i',
  };
  var resultCount = 0;
  final seen = <String>{};
  final topics = <String>{};
  var kCount = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] == 'd') continue;
    final name = t[0];
    if (name == 'p' || name == 'e' || name == 'a' || name == 'i') {
      if (name != subjectLetter ||
          t.length < 2 ||
          t.length > 3 ||
          t[1] != subject ||
          !seen.add(name)) {
        return _invalid(
          'tag $name de la aserción debe ser '
          'el sujeto del d (["$subjectLetter", <sujeto>, '
          '<hint ws(s)>?]), una sola vez',
        );
      }
      if (t.length == 3 && !_isWsRelay(t[2])) {
        return _invalid(
          'hint del tag $name debe ser '
          'relay ws(s)',
        );
      }
      continue;
    }
    if (name == 'k') {
      // Only 30385 carries `k`, the subject's NIP-73 type.
      kCount++;
      if (kind != 30385 || t.length != 2 || t[1] != externalType) {
        return _invalid(
          'tag k solo en 30385 y con el tipo '
          'NIP-73 del sujeto ("$externalType")',
        );
      }
      continue;
    }
    if (name == 't' && kind == 30382) {
      if (t.length != 2 || t[1].trim().isEmpty || !topics.add(t[1])) {
        return _invalid(
          'tema común t de 30382: '
          '["t", <tema no vacío>] sin repetir',
        );
      }
      resultCount++;
      continue;
    }
    final table = _results[kind]!;
    if (table.containsKey(name)) {
      if (!seen.add(name) ||
          t.length != 2 ||
          !_canonicalInteger.hasMatch(t[1])) {
        return _invalid(
          'resultado $name de $kind: '
          '["$name", <int>] una sola vez',
        );
      }
      final value = int.tryParse(t[1]);
      final cap = table[name];
      if (value == null || (cap != null && value > cap)) {
        return _invalid(
          'resultado $name de $kind fuera '
          'de rango (0-$cap)',
        );
      }
      resultCount++;
      continue;
    }
    if (_declaredInAnother(kind, name)) {
      return _invalid(
        'resultado $name no es de kind '
        '$kind según la tabla NIP-85',
      );
    }
    // Provider's own tag: passes and counts as a result.
    // Known generic tag (alt, expiration, client,
    // content-warning, emoji, NIP-32 L/l, and so on):
    // passes but asserts nothing by itself.
    if (!const {
      'alt',
      'expiration',
      'client',
      '-',
      'content-warning',
      'emoji',
      'L',
      'l',
    }.contains(name)) {
      resultCount++;
    }
  }
  if (kind == 30385 && kCount != 1) {
    return _invalid(
      'aserción 30385 sin tag k con el tipo '
      'NIP-73 del sujeto ("$externalType")',
    );
  }
  if (resultCount == 0) {
    return _invalid(
      'aserción kind $kind sin ningún tag de '
      'resultado: no afirma nada',
    );
  }
  return null;
}

String? _providersReason(Event event) {
  if (event.content.isNotEmpty && !isValidNip44Payload(event.content)) {
    return _invalid(
      'lista privada de proveedores 10040 en '
      'texto plano: va cifrada NIP-44 en content',
    );
  }
  final seen = <String>{};
  for (final t in event.tags) {
    if (t.isEmpty || !t[0].contains(':')) continue;
    final colonIndex = t[0].indexOf(':');
    final kind = int.tryParse(t[0].substring(0, colonIndex));
    final name = t[0].substring(colonIndex + 1);
    if (kind == null ||
        t[0].substring(0, colonIndex) != '$kind' ||
        !_results.containsKey(kind) ||
        // rank/comment_cnt/etc. appear in several tables:
        // it belongs to another kind only if it is not in
        // this one.
        (!_results[kind]!.containsKey(name) &&
            !(kind == 30382 && name == 't') &&
            (_declaredInAnother(kind, name) ||
                !_customTagName.hasMatch(name)))) {
      return _invalid(
        'declaración "${t[0]}" debe ser '
        '"<kind 30382-30385>:<tag de resultado de ese kind>"',
      );
    }
    if (t.length != 3 || !isLowercaseHex(t[1], 64) || !_isWsRelay(t[2])) {
      return _invalid(
        'declaración "${t[0]}" debe ser '
        '["${t[0]}", <pubkey del servicio>, <relay ws(s)>]',
      );
    }
    if (!seen.add('${t[0]} ${t[1]} ${t[2]}')) {
      return _invalid(
        'declaración "${t[0]}" repetida para '
        'el mismo proveedor y relay',
      );
    }
  }
  return null;
}

/// Returns null when [event] is not a NIP-85 event
/// (kinds 30382-30385 and 10040) or is well formed;
/// otherwise returns the rejection reason, starting with
/// `invalid:` and ending with `(NIP-85)`, ready to send
/// back to the publishing client.
String? invalidAssertionReason(Event event) {
  if (_results.containsKey(event.kind)) {
    return _assertionReason(event);
  }
  if (event.kind == 10040) return _providersReason(event);
  return null;
}
