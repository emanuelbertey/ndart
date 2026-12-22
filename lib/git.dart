/// NIP-34, relay side: git collaboration over Nostr.
///
/// Kinds: repository announcement 30617 and repository state
/// 30618 (addressable by author plus `d`; replacement is
/// resolved by NIP-01/SQLite), patch 1617 (content is
/// `git format-patch` output), pull request 1618 and its
/// update 1619, issue 1621, statuses 1630 open / 1631 applied
/// or resolved / 1632 closed / 1633 draft, and the grasp
/// server list 10317 (replaceable, `g` tags with ws/wss URLs).
///
/// The relay validates the shape and stores, broadcasts and
/// filters (`#a` to the 30617 announcement, `#e` to the root,
/// `#p` to the people involved, `#r` by commit, `#d` by
/// repository): it does not clone, apply patches or decide
/// which status counts — that is the client's job, taking the
/// most recent status from the author or a maintainer. It
/// also does not require the referenced announcement to be on
/// this relay: a patch may arrive before the repository it
/// targets.
///
/// Watch the generic tags: in these kinds `r` is a commit id
/// (not the NIP-24 web URL) and `t` is a free label of the
/// repository/PR/issue (not a lowercase hashtag); profile.dart
/// exempts them and their git shape is validated here.
/// Replies to an issue/patch/PR go as NIP-22 comments kind
/// 1111, already validated by comment.dart.
library;

import 'event.dart';

/// Kinds defined by NIP-34.
const kindsGit = {
  1617,
  1618,
  1619,
  1621,
  1630,
  1631,
  1632,
  1633,
  10317,
  30617,
  30618,
};

/// Whether [kind] is one of the NIP-34 git kinds.
bool isKindGit(int kind) => kindsGit.contains(kind);

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// Git commit id: SHA-1 (40 hex) or SHA-256 (64 hex).
final _commit = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');

/// Repository announcement coordinate: 30617:&lt;pubkey>:&lt;d>.
final _repositoryCoordinate = RegExp(
  r'^30617:([0-9a-f]{64}):(.+)$',
  dotAll: true,
);

bool _urlWithScheme(String value, Set<String> schemes) {
  if (value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

bool _urlWeb(String value) => _urlWithScheme(value, {'http', 'https'});

bool _urlRelay(String value) => _urlWithScheme(value, {'ws', 'wss'});

/// URL for `git clone`: https/git/ssh/nostr, or the scp form
/// (`git@host:path`), which is not a URI but is what git uses.
bool _urlClone(String value) {
  if (_urlWithScheme(value, {
    'http',
    'https',
    'git',
    'ssh',
    'git+ssh',
    'nostr',
  })) {
    return true;
  }
  return RegExp(r'^[^\s@]+@[^\s:]+:\S+$').hasMatch(value);
}

String _invalid(String detail) => 'invalid: $detail (NIP-34)';

/// Null if the event is not a git kind, or if it is well
/// formed; otherwise the rejection reason. The shape checked
/// depends on the kind: the 30617 announcement and the 30618
/// state carry no content and exactly one non-empty `d` (the
/// announcement may add `name`, `description`, `web`, `clone`,
/// `relays`, `maintainers`, a single `r` earliest-unique-commit
/// marked `euc`, a fork `u` and free `t` labels; the state
/// lists `refs/heads/...` / `refs/tags/...` tags pointing at
/// commit ids and an optional `HEAD`). Patches (1617), pull
/// requests (1618), PR updates (1619) and issues (1621) must
/// reference the repository with exactly one `a` tag holding
/// the `30617:pubkey:repo-id` coordinate and at least one `p`
/// tag for the repository owner; a patch and an issue need
/// non-empty content, a pull request needs a `c` tip commit
/// and a `clone` URL, and a PR update needs `E`/`P` tags for
/// the original pull request. Statuses (1630-1633) need exactly
/// one `e` tag marked `root`, and the applied-only tags (`q`,
/// `merge-commit`, `applied-as-commits`) are accepted only on
/// kind 1631. The grasp list 10317 carries no content and only
/// `g` tags with ws/wss server URLs. Commit ids are hex40
/// (SHA-1) or hex64 (SHA-256); repeated tags or values are
/// rejected where the spec allows only one.
String? invalidGitReason(Event event) {
  if (!isKindGit(event.kind)) return null;
  final v = _Validator(event);
  return switch (event.kind) {
    30617 => v.repo(),
    30618 => v.repositoryState(),
    1617 => v.patch(),
    1618 => v.pullRequest(),
    1619 => v.pullRequestUpdate(),
    1621 => v.issue(),
    10317 => v.graspList(),
    _ => v.status(),
  };
}

class _Validator {
  _Validator(this.event);
  final Event event;

  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];

  /// Single tag with a non-empty value; [isRequired] when
  /// it must be present.
  String? singleTag(String name, {bool isRequired = false}) {
    final ts = tags(name);
    if (ts.isEmpty) {
      return isRequired
          ? _invalid('kind ${event.kind} exige un tag $name')
          : null;
    }
    if (ts.length > 1) {
      return _invalid('tag $name duplicado en kind ${event.kind}');
    }
    if (ts.single.length < 2 || ts.single[1].trim().isEmpty) {
      return _invalid('tag $name sin valor en kind ${event.kind}');
    }
    return null;
  }

  /// Single non-empty `d` (it may contain spaces: the spec's
  /// nostr:// clone example percent-encodes the identifier).
  String? d() {
    final ts = tags('d');
    if (ts.length != 1 || ts.single.length < 2 || ts.single[1].isEmpty) {
      return _invalid('kind ${event.kind} exige exactamente un tag d no vacío');
    }
    return null;
  }

  /// Values of multi-value tags (web/clone/relays/maintainers/g):
  /// each tag carries one or more values, with no repeats
  /// across all of them.
  String? multiValue(
    String name,
    bool Function(String) isValid,
    String description,
  ) {
    final seen = <String>{};
    for (final t in tags(name)) {
      if (t.length < 2) {
        return _invalid(
          'tag $name sin valores, debe ser '
          '["$name", <$description>, ...]',
        );
      }
      for (final value in t.skip(1)) {
        if (!isValid(value)) {
          return _invalid('valor "$value" de tag $name no es $description');
        }
        if (!seen.add(value)) {
          return _invalid('valor repetido en tag $name: "$value"');
        }
      }
    }
    return null;
  }

  /// Involved `p` tags: unique hex64, ws(s) hint when present;
  /// at least one when [isRequired] (the repository owner).
  String? people({bool isRequired = false}) {
    final pTags = tags('p');
    if (isRequired && pTags.isEmpty) {
      return _invalid(
        'kind ${event.kind} exige al menos un tag p (dueño del repo)',
      );
    }
    final seen = <String>{};
    for (final t in pTags) {
      if (t.length < 2 || !_hex64.hasMatch(t[1])) {
        return _invalid('tag p debe ser pubkey hex64');
      }
      if (!seen.add(t[1])) return _invalid('tag p repetido');
      if (t.length >= 3 && t[2].isNotEmpty && !_urlRelay(t[2])) {
        return _invalid('relay hint del tag p no es ws(s)');
      }
    }
    return null;
  }

  /// Exactly one `a` tag with the 30617 announcement
  /// coordinate.
  String? referencedRepo() {
    final aTags = tags('a');
    if (aTags.length != 1 ||
        aTags.single.length < 2 ||
        !_repositoryCoordinate.hasMatch(aTags.single[1])) {
      return _invalid(
        'kind ${event.kind} exige exactamente un tag a '
        'a la coordenada 30617:<pubkey>:<repo-id>',
      );
    }
    final a = aTags.single;
    if (a.length >= 3 && a[2].isNotEmpty && !_urlRelay(a[2])) {
      return _invalid('relay hint del tag a no es ws(s)');
    }
    return null;
  }

  /// `r` tags = commit ids (euc, tip, merge...), optional
  /// marker only `euc`; the same commit+marker must not repeat.
  String? commitsR() {
    final seen = <String>{};
    for (final t in tags('r')) {
      if (t.length < 2 || !_commit.hasMatch(t[1])) {
        return _invalid(
          'tag r de kind ${event.kind} debe ser id de commit '
          'hex40/hex64, no una URL',
        );
      }
      if (t.length >= 3 && t[2].isNotEmpty && t[2] != 'euc') {
        return _invalid(
          'marcador del tag r debe ser "euc" si viene, no "${t[2]}"',
        );
      }
      if (!seen.add('${t[1]}|${t.length >= 3 ? t[2] : ''}')) {
        return _invalid('tag r repetido para el commit ${t[1]}');
      }
    }
    return null;
  }

  /// Free `t` labels (repository/PR/issue): non-empty and
  /// unique; they are not the lowercase NIP-24 hashtag.
  String? labels() {
    final seen = <String>{};
    for (final t in tags('t')) {
      if (t.length < 2 || t[1].trim().isEmpty) {
        return _invalid('tag t sin etiqueta en kind ${event.kind}');
      }
      if (!seen.add(t[1])) {
        return _invalid('etiqueta t repetida: "${t[1]}"');
      }
    }
    return null;
  }

  /// Single tag whose value is a commit id.
  String? singleCommit(String name, {bool isRequired = false}) {
    final reason = singleTag(name, isRequired: isRequired);
    if (reason != null) return reason;
    final ts = tags(name);
    if (ts.isNotEmpty && !_commit.hasMatch(ts.single[1])) {
      return _invalid('tag $name debe ser id de commit hex40/hex64');
    }
    return null;
  }

  /// `e` tags: hex64 with ws(s) hint and root/reply marker
  /// when present.
  String? eEvents() {
    for (final t in tags('e')) {
      if (t.length < 2 || !_hex64.hasMatch(t[1])) {
        return _invalid('tag e debe ser id de evento hex64');
      }
      if (t.length >= 3 && t[2].isNotEmpty && !_urlRelay(t[2])) {
        return _invalid('relay hint del tag e no es ws(s)');
      }
      if (t.length >= 4 &&
          t[3].isNotEmpty &&
          !const {'root', 'reply', 'mention'}.contains(t[3])) {
        return _invalid('marcador del tag e debe ser root/reply, no "${t[3]}"');
      }
    }
    return null;
  }

  String? repo() {
    if (event.content.isNotEmpty) {
      return _invalid('anuncio de repo kind 30617 con content no vacío');
    }
    return d() ??
        singleTag('name') ??
        singleTag('description') ??
        multiValue('web', _urlWeb, 'URL web http(s)') ??
        multiValue('clone', _urlClone, 'URL de clone git') ??
        multiValue('relays', _urlRelay, 'URL de relay ws(s)') ??
        multiValue('maintainers', _hex64.hasMatch, 'pubkey hex64') ??
        _rEuc() ??
        _uFork() ??
        labels();
  }

  /// In the announcement the only `r` is the earliest unique
  /// commit, marked `euc`.
  String? _rEuc() {
    final rs = tags('r');
    if (rs.length > 1) {
      return _invalid('anuncio 30617 con más de un tag r (solo el euc)');
    }
    if (rs.isEmpty) return null;
    final r = rs.single;
    if (r.length < 3 || !_commit.hasMatch(r[1]) || r[2] != 'euc') {
      return _invalid(
        'tag r del anuncio debe ser '
        '["r", <commit-id>, "euc"]',
      );
    }
    return null;
  }

  /// Subordinate fork `u`: 30617 coordinate and/or git URL
  /// separated by `|`, optional ws(s) hint and author pubkey.
  String? _uFork() {
    final reason = singleTag('u');
    if (reason != null) return reason;
    final uTags = tags('u');
    if (uTags.isEmpty) return null;
    final u = uTags.single;
    final parts = u[1].split('|');
    final ok = switch (parts.length) {
      1 => _repositoryCoordinate.hasMatch(parts[0]) || _urlClone(parts[0]),
      2 => _repositoryCoordinate.hasMatch(parts[0]) && _urlClone(parts[1]),
      _ => false,
    };
    if (!ok) {
      return _invalid(
        'tag u debe ser 30617:<pubkey>:<repo-id> y/o '
        'URL git separados por "|"',
      );
    }
    if (u.length >= 3 && u[2].isNotEmpty && !_urlRelay(u[2])) {
      return _invalid('relay hint del tag u no es ws(s)');
    }
    if (u.length >= 4 && u[3].isNotEmpty && !_hex64.hasMatch(u[3])) {
      return _invalid('autor del tag u debe ser pubkey hex64');
    }
    return null;
  }

  String? repositoryState() {
    if (event.content.isNotEmpty) {
      return _invalid('estado de repo kind 30618 con content no vacío');
    }
    final dReason = d();
    if (dReason != null) return dReason;
    final refs = <String>{};
    for (final t in event.tags) {
      if (t.isEmpty || !t[0].startsWith('refs/')) continue;
      final name = t[0];
      final branch = RegExp(r'^refs/(heads|tags)/(\S+)$').firstMatch(name);
      if (branch == null ||
          branch.group(2)!.contains('..') ||
          branch.group(2)!.endsWith('/') ||
          branch.group(2)!.endsWith('.lock')) {
        return _invalid(
          'ref "$name" debe ser '
          'refs/heads/<rama> o refs/tags/<tag>',
        );
      }
      if (t.length < 2 || !_commit.hasMatch(t[1])) {
        return _invalid('ref $name sin id de commit hex40/hex64');
      }
      if (!refs.add(name)) return _invalid('ref repetida: $name');
    }
    final headReason = singleTag('HEAD');
    if (headReason != null) return headReason;
    final heads = tags('HEAD');
    if (heads.isNotEmpty &&
        !RegExp(r'^ref: refs/heads/\S+$').hasMatch(heads.single[1])) {
      return _invalid('tag HEAD debe ser "ref: refs/heads/<rama>"');
    }
    return null;
  }

  String? patch() {
    if (event.content.trim().isEmpty) {
      return _invalid(
        'patch kind 1617 sin content (salida de git format-patch)',
      );
    }
    final ts = tags('t').map((t) => t.length >= 2 ? t[1] : '').toSet();
    if (ts.contains('root') && ts.contains('root-revision')) {
      return _invalid('patch no puede ser root y root-revision a la vez');
    }
    return referencedRepo() ??
        people(isRequired: true) ??
        commitsR() ??
        labels() ??
        eEvents() ??
        singleTag('subject') ??
        singleCommit('commit') ??
        singleCommit('parent-commit') ??
        _committer() ??
        _pgpSig();
  }

  String? _committer() {
    final reason = singleTag('committer');
    if (reason != null) return reason;
    final committerTags = tags('committer');
    if (committerTags.isEmpty) return null;
    final c = committerTags.single;
    final ts = c.length >= 4 ? int.tryParse(c[3]) : null;
    final tz = c.length >= 5 ? int.tryParse(c[4]) : null;
    if (c.length < 5 ||
        c[2].trim().isEmpty ||
        ts == null ||
        ts < 0 ||
        tz == null ||
        tz < -720 ||
        tz > 840) {
      return _invalid(
        'tag committer debe ser ["committer", <nombre>, '
        '<email>, <timestamp>, <offset en minutos>]',
      );
    }
    return null;
  }

  String? _pgpSig() {
    // May be empty: an unsigned commit.
    if (tags('commit-pgp-sig').length > 1) {
      return _invalid('tag commit-pgp-sig duplicado');
    }
    return null;
  }

  String? pullRequest() {
    return referencedRepo() ??
        people(isRequired: true) ??
        commitsR() ??
        labels() ??
        eEvents() ??
        singleTag('subject') ??
        singleCommit('c', isRequired: true) ??
        _requiredClone() ??
        _branchName() ??
        singleCommit('merge-base');
  }

  String? pullRequestUpdate() {
    if (event.content.isNotEmpty) {
      return _invalid(
        'actualización de PR kind 1619 con content '
        'no vacío',
      );
    }
    final eTags = tags('E');
    if (eTags.length != 1 ||
        eTags.single.length < 2 ||
        !_hex64.hasMatch(eTags.single[1])) {
      return _invalid(
        'kind 1619 exige exactamente un tag E con el '
        'id hex64 del PR',
      );
    }
    final pTags = tags('P');
    if (pTags.length != 1 ||
        pTags.single.length < 2 ||
        !_hex64.hasMatch(pTags.single[1])) {
      return _invalid(
        'kind 1619 exige exactamente un tag P con la '
        'pubkey hex64 del autor del PR',
      );
    }
    final kTags = tags('K');
    if (kTags.isNotEmpty &&
        (kTags.length > 1 ||
            kTags.single.length < 2 ||
            kTags.single[1] != '1618')) {
      return _invalid('tag K de kind 1619 debe ser "1618" si viene');
    }
    return referencedRepo() ??
        people(isRequired: true) ??
        commitsR() ??
        singleCommit('c', isRequired: true) ??
        _requiredClone() ??
        singleCommit('merge-base');
  }

  String? _requiredClone() {
    if (tags('clone').isEmpty) {
      return _invalid(
        'kind ${event.kind} exige al menos un tag clone '
        'con la URL de donde bajar el commit',
      );
    }
    return multiValue('clone', _urlClone, 'URL de clone git');
  }

  String? _branchName() {
    final reason = singleTag('branch-name');
    if (reason != null) return reason;
    final branchTags = tags('branch-name');
    if (branchTags.isNotEmpty && branchTags.single[1].contains(RegExp(r'\s'))) {
      return _invalid('tag branch-name con espacios');
    }
    return null;
  }

  String? issue() {
    if (event.content.trim().isEmpty) {
      return _invalid('issue kind 1621 sin content');
    }
    return referencedRepo() ??
        people(isRequired: true) ??
        commitsR() ??
        labels() ??
        singleTag('subject');
  }

  String? status() {
    final eReason = eEvents();
    if (eReason != null) return eReason;
    final eTags = tags('e');
    int withMarker(String marker) =>
        eTags.where((t) => t.length >= 4 && t[3] == marker).length;
    if (withMarker('root') != 1) {
      return _invalid(
        'estado kind ${event.kind} exige exactamente '
        'un tag e con marcador "root" (issue/PR/patch raíz)',
      );
    }
    if (withMarker('reply') > 1 ||
        eTags.length != withMarker('root') + withMarker('reply')) {
      return _invalid(
        'estado kind ${event.kind} solo admite el e '
        'root y a lo sumo un e reply (revisión aceptada)',
      );
    }
    final aTags = tags('a');
    if (aTags.length > 1 ||
        (aTags.isNotEmpty &&
            (aTags.single.length < 2 ||
                !_repositoryCoordinate.hasMatch(aTags.single[1])))) {
      return _invalid(
        'tag a del estado debe ser la coordenada '
        '30617:<pubkey>:<repo-id> si viene',
      );
    }
    // q (applied patches), merge-commit and applied-as-commits
    // only make sense in the applied status 1631.
    if (event.kind != 1631 &&
        (tags('q').isNotEmpty ||
            tags('merge-commit').isNotEmpty ||
            tags('applied-as-commits').isNotEmpty)) {
      return _invalid(
        'tags q/merge-commit/applied-as-commits solo '
        'en estado aplicado kind 1631',
      );
    }
    for (final t in tags('q')) {
      if (t.length < 2 || !_hex64.hasMatch(t[1])) {
        return _invalid('tag q debe ser id de evento hex64');
      }
      if (t.length >= 3 && t[2].isNotEmpty && !_urlRelay(t[2])) {
        return _invalid('relay hint del tag q no es ws(s)');
      }
      if (t.length >= 4 && t[3].isNotEmpty && !_hex64.hasMatch(t[3])) {
        return _invalid('autor del tag q debe ser pubkey hex64');
      }
    }
    return people(isRequired: true) ??
        commitsR() ??
        singleCommit('merge-commit') ??
        _appliedCommits();
  }

  String? _appliedCommits() {
    final ts = tags('applied-as-commits');
    if (ts.length > 1) {
      return _invalid('tag applied-as-commits duplicado');
    }
    if (ts.isEmpty) return null;
    if (ts.single.length < 2) {
      return _invalid('tag applied-as-commits sin commits');
    }
    final seen = <String>{};
    for (final commit in ts.single.skip(1)) {
      if (!_commit.hasMatch(commit)) {
        return _invalid(
          'applied-as-commits debe listar ids de commit hex40/hex64',
        );
      }
      if (!seen.add(commit)) {
        return _invalid('commit repetido en applied-as-commits');
      }
    }
    return null;
  }

  String? graspList() {
    if (event.content.isNotEmpty) {
      return _invalid('lista grasp kind 10317 con content no vacío');
    }
    // Here `g` is a ws(s) grasp server, not the geohash of
    // other kinds; an empty list withdraws the servers.
    return multiValue('g', _urlRelay, 'URL de servidor grasp ws(s)');
  }
}
