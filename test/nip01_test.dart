/// Conformidad NIP-01 al detalle (spec en referencia/nips/01.md):
/// escapes de serialización, hex64 exacto en filtros, CLOSED al
/// rechazar REQ, OK al rechazar EVENT, limit 0, listas vacías,
/// reemplazo de suscripción y de reemplazables con empate.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('serialización: solo escapes NIP-01, resto verbatim', () {
    final s = Event.serialize('ab', 1, 1, const [], 'a\u0001b\n"c\\d');
    expect(s, '[0,"ab",1,1,[],"a\u0001b\\n\\"c\\\\d"]');
  });

  test('serialización: todos los escapes y verbatim en tags', () {
    // \r \t \b \f escapan; \u000b (tab vertical), \u007f y el
    // unicode (incl. pares subrogados) van verbatim. También en
    // los tags, no solo en el contenido.
    final s = Event.serialize(
        'ab',
        1,
        1,
        const [
          ['t', 'x\ny']
        ],
        '\r\t\b\f\u000b\u007fá🚀');
    expect(
        s,
        '[0,"ab",1,1,[["t","x\\ny"]],'
        '"\\r\\t\\b\\f\u000b\u007fá🚀"]');
    // Sin especiales y vacío: solo comillas.
    expect(Event.serialize('ab', 1, 1, const [], ''), '[0,"ab",1,1,[],""]');
  });

  test('serialización: muchos tags contra la referencia', () {
    // La serialización arma todo en un StringBuffer; debe
    // dar byte a byte lo mismo que la referencia campo a
    // campo, con tags de varios valores, vacíos y escapes.
    String esc(String s) {
      var especial = false;
      for (var i = 0; i < s.length; i++) {
        final c = s.codeUnitAt(i);
        if (c < 0x20 || c == 0x22 || c == 0x5C) especial = true;
      }
      if (!especial) return '"$s"';
      final e = s
          .replaceAll(r'\', r'\\')
          .replaceAll('"', r'\"')
          .replaceAll('\n', r'\n')
          .replaceAll('\r', r'\r')
          .replaceAll('\t', r'\t')
          .replaceAll('\b', r'\b')
          .replaceAll('\f', r'\f');
      return '"$e"';
    }

    final tags = [
      ['e', 'a' * 64, '', 'root'],
      ['p', 'b' * 64],
      ['t', 'con "comillas" y \\ barra'],
      ['emoji', '🚀', 'https://ejemplo.com/x.png'],
      ['vacio'],
    ];
    final contenido = 'línea1\nlínea2 "citada" \\ áéí';
    final referencia = '[0,${esc('cd')},42,1,'
        '[${tags.map((t) => '[${t.map(esc).join(',')}]').join(',')}],'
        '${esc(contenido)}]';
    expect(Event.serialize('cd', 42, 1, tags, contenido), referencia);
  });

  test('conformidad WS NIP-01', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip01');
    final relay = RelayNostr(SqliteStore.open('${dir.path}/relay.db'));
    await relay.listen(port: 0);
    addTearDown(relay.stop);
    final cliente =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final claves = NostrKeys.generate();
    final nota = Event.create(claves, kind: 1, content: 'hola nip01');
    cliente.enviar(['EVENT', nota.toJson()]);
    expect((await cliente.siguiente())[2], isTrue);
    // Duplicado: OK true con prefijo duplicate.
    cliente.enviar(['EVENT', nota.toJson()]);
    final dup = await cliente.siguiente();
    expect(dup[2], isTrue);
    expect(dup[3], startsWith('duplicate:'));
    // EVENT mal formado con id: OK false invalid, no NOTICE.
    cliente.enviar([
      'EVENT',
      {'id': nota.id, 'kind': 'x'}
    ]);
    final mal = await cliente.siguiente();
    expect(mal[0], 'OK');
    expect(mal[2], isFalse);
    expect(mal[3], startsWith('invalid:'));
    // Tag vacío: invalid.
    final tagVacio =
        Event.create(claves, kind: 1, content: 'x', tags: [<String>[]]);
    cliente.enviar(['EVENT', tagVacio.toJson()]);
    expect((await cliente.siguiente())[3], startsWith('invalid:'));

    Future<List<dynamic>> req(String sub, Object filtro) async {
      cliente.enviar(['REQ', sub, filtro]);
      return cliente.siguiente();
    }

    // Prefijo en authors: CLOSED (MUST hex64 exacto).
    var r = await req('s1', {
      'authors': [claves.publicKey.substring(0, 8)]
    });
    expect(r[0], 'CLOSED');
    // #ee no es #<una letra>: CLOSED unsupported.
    r = await req('s2', {
      '#ee': [nota.id]
    });
    expect(r[0], 'CLOSED');
    expect(r[2], startsWith('unsupported:'));
    // REQ sin filtros: CLOSED, no NOTICE.
    cliente.enviar(['REQ', 's3']);
    expect((await cliente.siguiente())[0], 'CLOSED');
    // Lista vacía no matchea nada: EOSE directo.
    r = await req('s4', {'kinds': <int>[]});
    expect(r[0], 'EOSE');
    // limit 0: sin guardados, EOSE, suscripción viva.
    r = await req('s5', {
      'kinds': [1],
      'limit': 0
    });
    expect(r[0], 'EOSE');
    final otra = Event.create(claves, kind: 1, content: 'en vivo');
    cliente.enviar(['EVENT', otra.toJson()]);
    // Llegan OK y EVENT de s4? no (kinds vacío) ni s1/s2/s3
    // (rechazadas): solo s5 en vivo.
    final msgs = [await cliente.siguiente(), await cliente.siguiente()];
    expect(msgs.map((m) => m[0]), containsAll(['OK', 'EVENT']));
    expect(msgs.firstWhere((m) => m[0] == 'EVENT')[1], 's5');
    // REQ rechazado con id existente baja la suscripción vieja.
    r = await req('s5', {
      'authors': ['zz']
    });
    expect(r[0], 'CLOSED');
    final tercera = Event.create(claves, kind: 1, content: 'ya no');
    cliente.enviar(['EVENT', tercera.toJson()]);
    expect((await cliente.siguiente())[0], 'OK'); // sin EVENT s5
  });
}
