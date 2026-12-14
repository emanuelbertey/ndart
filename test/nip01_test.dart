/// Conformidad NIP-01 al detalle (spec en referencia/nips/01.md):
/// escapes de serialización, hex64 exacto en filtros, CLOSED al
/// rechazar REQ, OK al rechazar EVENT, limit 0, listas vacías,
/// reemplazo de suscripción y de reemplazables con empate.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('serialización: solo escapes NIP-01, resto verbatim', () {
    final s = Evento.serializar('ab', 1, 1, const [], 'a\u0001b\n"c\\d');
    expect(s, '[0,"ab",1,1,[],"a\u0001b\\n\\"c\\\\d"]');
  });

  test('serialización: todos los escapes y verbatim en tags', () {
    // \r \t \b \f escapan; \u000b (tab vertical), \u007f y el
    // unicode (incl. pares subrogados) van verbatim. También en
    // los tags, no solo en el contenido.
    final s = Evento.serializar(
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
    expect(Evento.serializar('ab', 1, 1, const [], ''), '[0,"ab",1,1,[],""]');
  });

  test('conformidad WS NIP-01', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip01');
    final relay = RelayNostr(AlmacenSqlite.abrir('${dir.path}/relay.db'));
    await relay.escuchar(puerto: 0);
    addTearDown(relay.detener);
    final cliente =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    final claves = ClavesNostr.generar();
    final nota = Evento.crear(claves, kind: 1, content: 'hola nip01');
    cliente.enviar(['EVENT', nota.aJson()]);
    expect((await cliente.siguiente())[2], isTrue);
    // Duplicado: OK true con prefijo duplicate.
    cliente.enviar(['EVENT', nota.aJson()]);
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
        Evento.crear(claves, kind: 1, content: 'x', tags: [<String>[]]);
    cliente.enviar(['EVENT', tagVacio.aJson()]);
    expect((await cliente.siguiente())[3], startsWith('invalid:'));

    Future<List<dynamic>> req(String sub, Object filtro) async {
      cliente.enviar(['REQ', sub, filtro]);
      return cliente.siguiente();
    }

    // Prefijo en authors: CLOSED (MUST hex64 exacto).
    var r = await req('s1', {
      'authors': [claves.publica.substring(0, 8)]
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
    final otra = Evento.crear(claves, kind: 1, content: 'en vivo');
    cliente.enviar(['EVENT', otra.aJson()]);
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
    final tercera = Evento.crear(claves, kind: 1, content: 'ya no');
    cliente.enviar(['EVENT', tercera.aJson()]);
    expect((await cliente.siguiente())[0], 'OK'); // sin EVENT s5
  });
}
