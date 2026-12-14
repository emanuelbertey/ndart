/// NIP-75 objetivos de zap (fundraising), parte relay: kind
/// 9041 regular, descripción humana en `content`, se fondea
/// zapeando el evento (receipts 9735 con `#e` al objetivo,
/// que ya filtra NIP-01/SQLite). Acá solo se valida la forma.
///
/// Obligatorios según la spec: un solo `amount` (objetivo en
/// millisats, entero positivo) y un solo `relays` con al
/// menos una URL ws(s) sin repetir —ahí se mandan y se cuentan
/// los zaps, así que un objetivo sin relays no se puede
/// tallyar—. Opcionales conocidos, si vienen, con su forma:
/// `closed_at` timestamp unix (los receipts posteriores no
/// cuentan; eso lo decide el cliente al sumar), `image` URL
/// http(s), `summary` texto, `r` URL http(s) sin repetir y
/// `a` coordenada de un direccionable (kind 30000-39999) con
/// hint ws(s) opcional, sin repetir. Los beneficiarios
/// múltiples van en tags `zap` de NIP-57, que valida
/// `zap.dart` donde aparezcan.
///
/// También se valida el tag `goal` donde aparezca: un
/// direccionable enlaza su objetivo con
/// `["goal", <id hex64>, <relay hint ws(s)?>]`, sin repetir
/// el mismo objetivo. Tags desconocidos pasan.
library;

import 'evento.dart';

const kindObjetivoZap = 9041;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _entero = RegExp(r'^\d+$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

bool _urlValida(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

String _invalido(String detalle) => 'invalid: $detalle (NIP-75)';

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Tag `goal` en cualquier kind: null si está bien.
String? _motivoGoal(Evento evento) {
  final vistos = <String>{};
  for (final tag in _tags(evento, 'goal')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length == 3 && !_urlValida(tag[2], {'ws', 'wss'}))) {
      return _invalido('tag goal debe ser ["goal", <id hex64>, '
          '<relay hint ws(s) opcional>]');
    }
    if (!vistos.add(tag[1])) {
      return _invalido('tag goal repetido para el mismo objetivo');
    }
  }
  return null;
}

/// null si no es objetivo ni trae tag `goal`, o si está bien
/// formado; motivo de rechazo si no.
String? motivoObjetivoZapInvalido(Evento evento) {
  if (evento.kind != kindObjetivoZap && !evento.tieneTag('goal')) {
    return null;
  }
  final motivoGoal = _motivoGoal(evento);
  if (motivoGoal != null) return motivoGoal;
  if (evento.kind != kindObjetivoZap) return null;

  if (evento.content.trim().isEmpty) {
    return _invalido('objetivo de zap sin descripción en content');
  }

  // amount: exactamente uno, millisats enteros positivos.
  final amounts = _tags(evento, 'amount');
  if (amounts.length != 1 ||
      amounts.single.length != 2 ||
      !_entero.hasMatch(amounts.single[1]) ||
      amounts.single[1].length > 18 ||
      BigInt.parse(amounts.single[1]) <= BigInt.zero) {
    return _invalido('objetivo de zap exige un solo tag amount '
        'en millisats enteros positivos');
  }

  // relays: exactamente uno, con al menos una URL ws(s) sin
  // repetir; ahí se publican y se cuentan los receipts.
  final relays = _tags(evento, 'relays');
  if (relays.length != 1 || relays.single.length < 2) {
    return _invalido('objetivo de zap exige un solo tag relays '
        'con al menos un relay donde contar los zaps');
  }
  final urls = relays.single.sublist(1);
  if (urls.any((u) => !_urlValida(u, {'ws', 'wss'})) ||
      urls.toSet().length != urls.length) {
    return _invalido('tag relays del objetivo con URLs ws(s) '
        'sin repetir');
  }

  // closed_at opcional: timestamp unix en segundos.
  final cerrados = _tags(evento, 'closed_at');
  if (cerrados.length > 1) {
    return _invalido('tag closed_at duplicado en objetivo de zap');
  }
  if (cerrados.isNotEmpty) {
    final tag = cerrados.single;
    final valor = tag.length == 2 ? int.tryParse(tag[1]) : null;
    if (valor == null || valor <= 0 || tag[1] != '$valor') {
      return _invalido('closed_at del objetivo no es timestamp '
          'unix en segundos');
    }
  }

  // image/summary opcionales, únicos y con forma.
  final imagenes = _tags(evento, 'image');
  if (imagenes.length > 1 ||
      (imagenes.isNotEmpty &&
          (imagenes.single.length != 2 ||
              !_urlValida(imagenes.single[1], {'http', 'https'})))) {
    return _invalido('image del objetivo debe ser una sola URL '
        'http(s)');
  }
  final resumenes = _tags(evento, 'summary');
  if (resumenes.length > 1 ||
      (resumenes.isNotEmpty &&
          (resumenes.single.length != 2 ||
              resumenes.single[1].trim().isEmpty))) {
    return _invalido('summary del objetivo debe ser un solo '
        'texto no vacío');
  }

  // r/a opcionales que enlazan el objetivo a una URL o a un
  // evento direccionable, sin repetir destino.
  final referencias = <String>{};
  for (final tag in _tags(evento, 'r')) {
    if (tag.length != 2 || !_urlValida(tag[1], {'http', 'https'})) {
      return _invalido('tag r del objetivo debe ser una URL '
          'http(s)');
    }
    if (!referencias.add('r:${tag[1]}')) {
      return _invalido('tag r repetido en objetivo de zap');
    }
  }
  for (final tag in _tags(evento, 'a')) {
    final m = tag.length >= 2 ? _coordenada.firstMatch(tag[1]) : null;
    final kind = m == null ? null : int.tryParse(m.group(1)!);
    if (tag.length < 2 ||
        tag.length > 3 ||
        kind == null ||
        kind < 30000 ||
        kind > 39999 ||
        (tag.length == 3 && !_urlValida(tag[2], {'ws', 'wss'}))) {
      return _invalido('tag a del objetivo debe ser coordenada '
          'de direccionable kind:pubkey:d (30000-39999) con '
          'hint ws(s) opcional');
    }
    if (!referencias.add('a:${tag[1]}')) {
      return _invalido('tag a repetido en objetivo de zap');
    }
  }
  return null;
}
