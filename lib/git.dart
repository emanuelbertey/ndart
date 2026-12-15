/// NIP-34, parte relay: colaboración git sobre Nostr.
///
/// Kinds: anuncio de repositorio 30617 y estado 30618
/// (direccionables por autor+`d`, el reemplazo lo resuelve
/// NIP-01/SQLite), patch 1617 (content = salida de
/// `git format-patch`), pull request 1618 y su actualización
/// 1619, issue 1621, estados 1630 abierto / 1631 aplicado o
/// resuelto / 1632 cerrado / 1633 borrador, y lista de
/// servidores grasp 10317 (reemplazable, tags `g` ws(s)).
///
/// El relay valida la forma y guarda/difunde/filtra (`#a` al
/// anuncio 30617, `#e` al root, `#p` a los involucrados, `#r`
/// por commit, `#d` por repo): no clona, no aplica patches ni
/// decide qué estado vale —eso es del cliente, que toma el
/// estado más reciente del autor o de un maintainer—. Tampoco
/// exige que el anuncio referenciado esté en este relay: un
/// patch puede llegar antes que el repo que lo recibe.
///
/// Ojo con los tags genéricos: en estos kinds `r` es un id de
/// commit (no la URL web de NIP-24) y `t` es etiqueta libre
/// del repo/PR/issue (no hashtag minúscula); perfil.dart los
/// exceptúa y acá se valida su forma git. Las respuestas a
/// issue/patch/PR van como comentario NIP-22 kind 1111, que
/// ya valida comentario.dart.
///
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
/// repository/PR/issue (not a lowercase hashtag); perfil.dart
/// exempts them and their git shape is validated here.
/// Replies to an issue/patch/PR go as NIP-22 comments kind
/// 1111, already validated by comentario.dart.
library;

import 'evento.dart';

/// Kinds que define NIP-34.
///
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
bool esKindGit(int kind) => kindsGit.contains(kind);

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// Id de commit git: SHA-1 (40 hex) o SHA-256 (64 hex).
final _commit = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');

/// Coordenada del anuncio de repo: 30617:&lt;pubkey>:&lt;d>.
final _coordRepo = RegExp(r'^30617:([0-9a-f]{64}):(.+)$', dotAll: true);

bool _urlConEsquema(String valor, Set<String> esquemas) {
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

bool _urlWeb(String valor) => _urlConEsquema(valor, {'http', 'https'});

bool _urlRelay(String valor) => _urlConEsquema(valor, {'ws', 'wss'});

/// URL para `git clone`: https/git/ssh/nostr o forma scp
/// (`git@host:path`), que no es URI pero es lo que usa git.
bool _urlClone(String valor) {
  if (_urlConEsquema(
      valor, {'http', 'https', 'git', 'ssh', 'git+ssh', 'nostr'})) {
    return true;
  }
  return RegExp(r'^[^\s@]+@[^\s:]+:\S+$').hasMatch(valor);
}

String _invalido(String detalle) => 'invalid: $detalle (NIP-34)';

/// null si no es un kind git o si está bien formado.
///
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
String? motivoGitInvalido(Evento evento) {
  if (!esKindGit(evento.kind)) return null;
  final v = _Validador(evento);
  return switch (evento.kind) {
    30617 => v.repo(),
    30618 => v.estadoRepo(),
    1617 => v.patch(),
    1618 => v.pullRequest(),
    1619 => v.actualizacionPr(),
    1621 => v.issue(),
    10317 => v.listaGrasp(),
    _ => v.estado(),
  };
}

class _Validador {
  _Validador(this.evento);
  final Evento evento;

  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  /// Tag único con valor no vacío; [requerido] si debe venir.
  String? unico(String nombre, {bool requerido = false}) {
    final ts = tags(nombre);
    if (ts.isEmpty) {
      return requerido
          ? _invalido('kind ${evento.kind} exige un tag $nombre')
          : null;
    }
    if (ts.length > 1) {
      return _invalido('tag $nombre duplicado en kind ${evento.kind}');
    }
    if (ts.single.length < 2 || ts.single[1].trim().isEmpty) {
      return _invalido('tag $nombre sin valor en kind ${evento.kind}');
    }
    return null;
  }

  /// `d` único no vacío (puede llevar espacios: el ejemplo de
  /// la spec de clone nostr:// percent-encodea el identificador).
  String? d() {
    final ts = tags('d');
    if (ts.length != 1 || ts.single.length < 2 || ts.single[1].isEmpty) {
      return _invalido(
          'kind ${evento.kind} exige exactamente un tag d no vacío');
    }
    return null;
  }

  /// Valores de tags multivalor (web/clone/relays/maintainers/g):
  /// cada tag trae uno o más valores, sin repetir entre todos.
  String? multivalor(
      String nombre, bool Function(String) valido, String descripcion) {
    final vistos = <String>{};
    for (final t in tags(nombre)) {
      if (t.length < 2) {
        return _invalido('tag $nombre sin valores, debe ser '
            '["$nombre", <$descripcion>, ...]');
      }
      for (final valor in t.skip(1)) {
        if (!valido(valor)) {
          return _invalido('valor "$valor" de tag $nombre no es $descripcion');
        }
        if (!vistos.add(valor)) {
          return _invalido('valor repetido en tag $nombre: "$valor"');
        }
      }
    }
    return null;
  }

  /// Tags `p` involucrados: hex64 sin repetir, hint ws(s) si
  /// viene; al menos uno si [requerido] (dueño del repo).
  String? personas({bool requerido = false}) {
    final ps = tags('p');
    if (requerido && ps.isEmpty) {
      return _invalido(
          'kind ${evento.kind} exige al menos un tag p (dueño del repo)');
    }
    final vistos = <String>{};
    for (final t in ps) {
      if (t.length < 2 || !_hex64.hasMatch(t[1])) {
        return _invalido('tag p debe ser pubkey hex64');
      }
      if (!vistos.add(t[1])) return _invalido('tag p repetido');
      if (t.length >= 3 && t[2].isNotEmpty && !_urlRelay(t[2])) {
        return _invalido('relay hint del tag p no es ws(s)');
      }
    }
    return null;
  }

  /// Exactamente un `a` a la coordenada del anuncio 30617.
  String? repoReferenciado() {
    final as = tags('a');
    if (as.length != 1 ||
        as.single.length < 2 ||
        !_coordRepo.hasMatch(as.single[1])) {
      return _invalido('kind ${evento.kind} exige exactamente un tag a '
          'a la coordenada 30617:<pubkey>:<repo-id>');
    }
    final a = as.single;
    if (a.length >= 3 && a[2].isNotEmpty && !_urlRelay(a[2])) {
      return _invalido('relay hint del tag a no es ws(s)');
    }
    return null;
  }

  /// Tags `r` = ids de commit (euc, tip, merge...), marcador
  /// opcional solo `euc`; sin repetir el mismo commit+marcador.
  String? commitsR() {
    final vistos = <String>{};
    for (final t in tags('r')) {
      if (t.length < 2 || !_commit.hasMatch(t[1])) {
        return _invalido('tag r de kind ${evento.kind} debe ser id de commit '
            'hex40/hex64, no una URL');
      }
      if (t.length >= 3 && t[2].isNotEmpty && t[2] != 'euc') {
        return _invalido(
            'marcador del tag r debe ser "euc" si viene, no "${t[2]}"');
      }
      if (!vistos.add('${t[1]}|${t.length >= 3 ? t[2] : ''}')) {
        return _invalido('tag r repetido para el commit ${t[1]}');
      }
    }
    return null;
  }

  /// Etiquetas `t` libres (repo/PR/issue): no vacías, sin
  /// repetir; no son el hashtag minúscula de NIP-24.
  String? etiquetas() {
    final vistos = <String>{};
    for (final t in tags('t')) {
      if (t.length < 2 || t[1].trim().isEmpty) {
        return _invalido('tag t sin etiqueta en kind ${evento.kind}');
      }
      if (!vistos.add(t[1])) {
        return _invalido('etiqueta t repetida: "${t[1]}"');
      }
    }
    return null;
  }

  /// Tag único cuyo valor es un id de commit.
  String? commitUnico(String nombre, {bool requerido = false}) {
    final motivo = unico(nombre, requerido: requerido);
    if (motivo != null) return motivo;
    final ts = tags(nombre);
    if (ts.isNotEmpty && !_commit.hasMatch(ts.single[1])) {
      return _invalido('tag $nombre debe ser id de commit hex40/hex64');
    }
    return null;
  }

  /// Tags `e` hex64 con hint ws(s) y marcador root/reply si viene.
  String? eventosE() {
    for (final t in tags('e')) {
      if (t.length < 2 || !_hex64.hasMatch(t[1])) {
        return _invalido('tag e debe ser id de evento hex64');
      }
      if (t.length >= 3 && t[2].isNotEmpty && !_urlRelay(t[2])) {
        return _invalido('relay hint del tag e no es ws(s)');
      }
      if (t.length >= 4 &&
          t[3].isNotEmpty &&
          !const {'root', 'reply', 'mention'}.contains(t[3])) {
        return _invalido(
            'marcador del tag e debe ser root/reply, no "${t[3]}"');
      }
    }
    return null;
  }

  String? repo() {
    if (evento.content.isNotEmpty) {
      return _invalido('anuncio de repo kind 30617 con content no vacío');
    }
    return d() ??
        unico('name') ??
        unico('description') ??
        multivalor('web', _urlWeb, 'URL web http(s)') ??
        multivalor('clone', _urlClone, 'URL de clone git') ??
        multivalor('relays', _urlRelay, 'URL de relay ws(s)') ??
        multivalor('maintainers', _hex64.hasMatch, 'pubkey hex64') ??
        _rEuc() ??
        _uFork() ??
        etiquetas();
  }

  /// En el anuncio el único `r` es el earliest unique commit,
  /// marcado `euc`.
  String? _rEuc() {
    final rs = tags('r');
    if (rs.length > 1) {
      return _invalido('anuncio 30617 con más de un tag r (solo el euc)');
    }
    if (rs.isEmpty) return null;
    final r = rs.single;
    if (r.length < 3 || !_commit.hasMatch(r[1]) || r[2] != 'euc') {
      return _invalido('tag r del anuncio debe ser '
          '["r", <commit-id>, "euc"]');
    }
    return null;
  }

  /// `u` de fork subordinado: coordenada 30617 y/o URL git
  /// separadas por `|`, hint ws(s) y pubkey del autor opcionales.
  String? _uFork() {
    final motivo = unico('u');
    if (motivo != null) return motivo;
    final us = tags('u');
    if (us.isEmpty) return null;
    final u = us.single;
    final partes = u[1].split('|');
    final ok = switch (partes.length) {
      1 => _coordRepo.hasMatch(partes[0]) || _urlClone(partes[0]),
      2 => _coordRepo.hasMatch(partes[0]) && _urlClone(partes[1]),
      _ => false,
    };
    if (!ok) {
      return _invalido('tag u debe ser 30617:<pubkey>:<repo-id> y/o '
          'URL git separados por "|"');
    }
    if (u.length >= 3 && u[2].isNotEmpty && !_urlRelay(u[2])) {
      return _invalido('relay hint del tag u no es ws(s)');
    }
    if (u.length >= 4 && u[3].isNotEmpty && !_hex64.hasMatch(u[3])) {
      return _invalido('autor del tag u debe ser pubkey hex64');
    }
    return null;
  }

  String? estadoRepo() {
    if (evento.content.isNotEmpty) {
      return _invalido('estado de repo kind 30618 con content no vacío');
    }
    final motivoD = d();
    if (motivoD != null) return motivoD;
    final refs = <String>{};
    for (final t in evento.tags) {
      if (t.isEmpty || !t[0].startsWith('refs/')) continue;
      final nombre = t[0];
      final rama = RegExp(r'^refs/(heads|tags)/(\S+)$').firstMatch(nombre);
      if (rama == null ||
          rama.group(2)!.contains('..') ||
          rama.group(2)!.endsWith('/') ||
          rama.group(2)!.endsWith('.lock')) {
        return _invalido('ref "$nombre" debe ser '
            'refs/heads/<rama> o refs/tags/<tag>');
      }
      if (t.length < 2 || !_commit.hasMatch(t[1])) {
        return _invalido('ref $nombre sin id de commit hex40/hex64');
      }
      if (!refs.add(nombre)) return _invalido('ref repetida: $nombre');
    }
    final motivoHead = unico('HEAD');
    if (motivoHead != null) return motivoHead;
    final heads = tags('HEAD');
    if (heads.isNotEmpty &&
        !RegExp(r'^ref: refs/heads/\S+$').hasMatch(heads.single[1])) {
      return _invalido('tag HEAD debe ser "ref: refs/heads/<rama>"');
    }
    return null;
  }

  String? patch() {
    if (evento.content.trim().isEmpty) {
      return _invalido(
          'patch kind 1617 sin content (salida de git format-patch)');
    }
    final ts = tags('t').map((t) => t.length >= 2 ? t[1] : '').toSet();
    if (ts.contains('root') && ts.contains('root-revision')) {
      return _invalido('patch no puede ser root y root-revision a la vez');
    }
    return repoReferenciado() ??
        personas(requerido: true) ??
        commitsR() ??
        etiquetas() ??
        eventosE() ??
        unico('subject') ??
        commitUnico('commit') ??
        commitUnico('parent-commit') ??
        _committer() ??
        _pgpSig();
  }

  String? _committer() {
    final motivo = unico('committer');
    if (motivo != null) return motivo;
    final cs = tags('committer');
    if (cs.isEmpty) return null;
    final c = cs.single;
    final ts = c.length >= 4 ? int.tryParse(c[3]) : null;
    final tz = c.length >= 5 ? int.tryParse(c[4]) : null;
    if (c.length < 5 ||
        c[2].trim().isEmpty ||
        ts == null ||
        ts < 0 ||
        tz == null ||
        tz < -720 ||
        tz > 840) {
      return _invalido('tag committer debe ser ["committer", <nombre>, '
          '<email>, <timestamp>, <offset en minutos>]');
    }
    return null;
  }

  String? _pgpSig() {
    // Puede venir vacío: commit sin firmar.
    if (tags('commit-pgp-sig').length > 1) {
      return _invalido('tag commit-pgp-sig duplicado');
    }
    return null;
  }

  String? pullRequest() {
    return repoReferenciado() ??
        personas(requerido: true) ??
        commitsR() ??
        etiquetas() ??
        eventosE() ??
        unico('subject') ??
        commitUnico('c', requerido: true) ??
        _cloneRequerido() ??
        _branchName() ??
        commitUnico('merge-base');
  }

  String? actualizacionPr() {
    if (evento.content.isNotEmpty) {
      return _invalido('actualización de PR kind 1619 con content '
          'no vacío');
    }
    final es = tags('E');
    if (es.length != 1 ||
        es.single.length < 2 ||
        !_hex64.hasMatch(es.single[1])) {
      return _invalido('kind 1619 exige exactamente un tag E con el '
          'id hex64 del PR');
    }
    final ps = tags('P');
    if (ps.length != 1 ||
        ps.single.length < 2 ||
        !_hex64.hasMatch(ps.single[1])) {
      return _invalido('kind 1619 exige exactamente un tag P con la '
          'pubkey hex64 del autor del PR');
    }
    final ks = tags('K');
    if (ks.isNotEmpty &&
        (ks.length > 1 || ks.single.length < 2 || ks.single[1] != '1618')) {
      return _invalido('tag K de kind 1619 debe ser "1618" si viene');
    }
    return repoReferenciado() ??
        personas(requerido: true) ??
        commitsR() ??
        commitUnico('c', requerido: true) ??
        _cloneRequerido() ??
        commitUnico('merge-base');
  }

  String? _cloneRequerido() {
    if (tags('clone').isEmpty) {
      return _invalido('kind ${evento.kind} exige al menos un tag clone '
          'con la URL de donde bajar el commit');
    }
    return multivalor('clone', _urlClone, 'URL de clone git');
  }

  String? _branchName() {
    final motivo = unico('branch-name');
    if (motivo != null) return motivo;
    final bs = tags('branch-name');
    if (bs.isNotEmpty && bs.single[1].contains(RegExp(r'\s'))) {
      return _invalido('tag branch-name con espacios');
    }
    return null;
  }

  String? issue() {
    if (evento.content.trim().isEmpty) {
      return _invalido('issue kind 1621 sin content');
    }
    return repoReferenciado() ??
        personas(requerido: true) ??
        commitsR() ??
        etiquetas() ??
        unico('subject');
  }

  String? estado() {
    final motivoE = eventosE();
    if (motivoE != null) return motivoE;
    final es = tags('e');
    int conMarcador(String marcador) =>
        es.where((t) => t.length >= 4 && t[3] == marcador).length;
    if (conMarcador('root') != 1) {
      return _invalido('estado kind ${evento.kind} exige exactamente '
          'un tag e con marcador "root" (issue/PR/patch raíz)');
    }
    if (conMarcador('reply') > 1 ||
        es.length != conMarcador('root') + conMarcador('reply')) {
      return _invalido('estado kind ${evento.kind} solo admite el e '
          'root y a lo sumo un e reply (revisión aceptada)');
    }
    final as = tags('a');
    if (as.length > 1 ||
        (as.isNotEmpty &&
            (as.single.length < 2 || !_coordRepo.hasMatch(as.single[1])))) {
      return _invalido('tag a del estado debe ser la coordenada '
          '30617:<pubkey>:<repo-id> si viene');
    }
    // q (patches aplicados), merge-commit y applied-as-commits
    // solo tienen sentido en el estado aplicado 1631.
    if (evento.kind != 1631 &&
        (tags('q').isNotEmpty ||
            tags('merge-commit').isNotEmpty ||
            tags('applied-as-commits').isNotEmpty)) {
      return _invalido('tags q/merge-commit/applied-as-commits solo '
          'en estado aplicado kind 1631');
    }
    for (final t in tags('q')) {
      if (t.length < 2 || !_hex64.hasMatch(t[1])) {
        return _invalido('tag q debe ser id de evento hex64');
      }
      if (t.length >= 3 && t[2].isNotEmpty && !_urlRelay(t[2])) {
        return _invalido('relay hint del tag q no es ws(s)');
      }
      if (t.length >= 4 && t[3].isNotEmpty && !_hex64.hasMatch(t[3])) {
        return _invalido('autor del tag q debe ser pubkey hex64');
      }
    }
    return personas(requerido: true) ??
        commitsR() ??
        commitUnico('merge-commit') ??
        _aplicados();
  }

  String? _aplicados() {
    final ts = tags('applied-as-commits');
    if (ts.length > 1) {
      return _invalido('tag applied-as-commits duplicado');
    }
    if (ts.isEmpty) return null;
    if (ts.single.length < 2) {
      return _invalido('tag applied-as-commits sin commits');
    }
    final vistos = <String>{};
    for (final commit in ts.single.skip(1)) {
      if (!_commit.hasMatch(commit)) {
        return _invalido(
            'applied-as-commits debe listar ids de commit hex40/hex64');
      }
      if (!vistos.add(commit)) {
        return _invalido('commit repetido en applied-as-commits');
      }
    }
    return null;
  }

  String? listaGrasp() {
    if (evento.content.isNotEmpty) {
      return _invalido('lista grasp kind 10317 con content no vacío');
    }
    // g acá es servidor grasp ws(s), no el geohash de otros
    // kinds; lista vacía retira los servidores.
    return multivalor('g', _urlRelay, 'URL de servidor grasp ws(s)');
  }
}
