/// Test NIP-05 por WebSocket: identificador DNS `nip05` en
/// kind 0 en vivo (normal, raíz `_@domain`, subdominio con
/// guiones/puntos/guión bajo en el local-part, dominio en
/// mayúsculas —DNS no distingue caso— y `nip05` vacío que
/// retira el identificador), ficha 31990 con nip05 válido e
/// inválido, y rechazos sin guardar ni pisar el perfil válido
/// (sin `@`, doble `@`, local-part con mayúsculas/espacio/`+`,
/// punto inicial/final/doble, dominio sin punto, etiqueta
/// vacía o con guión al borde, guión bajo en el dominio,
/// puerto, ruta, IP, TLD de una letra, nip05 no string).
/// Verificar el `.well-known/nostr.json` es del cliente; el
/// relay solo valida la forma. NIP-11 declara 5 (no 65/66).
import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-05: identificador DNS en metadata kind 0', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final autor = ClavesNostr.generar();
    final raiz = ClavesNostr.generar();
    final otra = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cAutor = await rt.conectar();
    final cRaiz = await rt.conectar();
    final cOtra = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [0]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Evento perfil(ClavesNostr quien, Object? nip05, int creado) =>
        Evento.crear(quien,
            kind: 0,
            content: jsonEncode({'name': 'Ana', 'nip05': nip05}),
            createdAt: creado);

    final valido = perfil(autor, 'ana@example.com', ahora);
    expect((await publicar(cAutor, valido))[2], isTrue);
    var m = await lector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], valido.id);
    expect(jsonDecode(m[2]['content'] as String)['nip05'], 'ana@example.com');

    // Raíz: _@domain se muestra como el dominio solo.
    final deRaiz = perfil(raiz, '_@example.com', ahora);
    expect((await publicar(cRaiz, deRaiz))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], deRaiz.id);

    // Local-part con . _ - y dígitos, subdominio con guión,
    // dominio en mayúsculas: entra tal cual, sin normalizar.
    final completo =
        perfil(otra, 'ana.maria_2-x@Nostr.Example-Domain.com', ahora);
    expect((await publicar(cOtra, completo))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], completo.id);
    lector.enviar(['CLOSE', 'vivo']);

    // Ficha 31990: el content tipo metadata exige la misma forma.
    final fichaOk = Evento.crear(otra,
        kind: 31990,
        content: jsonEncode({'name': 'App', 'nip05': 'app@example.com'}),
        tags: [
          ['d', 'app1'],
          ['k', '1'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cOtra, fichaOk))[2], isTrue);
    final fichaMala = Evento.crear(otra,
        kind: 31990,
        content: jsonEncode({'name': 'App', 'nip05': 'App@example.com'}),
        tags: [
          ['d', 'app2'],
          ['k', '1'],
        ],
        createdAt: ahora + 2);
    final okFicha = await publicar(cOtra, fichaMala);
    expect(okFicha[2], isFalse);
    expect(okFicha[3], contains('NIP-05'));

    final invalidos = <(String, Object?)>[
      ('sin arroba', 'ana.example.com'),
      ('doble arroba', 'ana@x@example.com'),
      ('local vacío', '@example.com'),
      ('dominio vacío', 'ana@'),
      ('local con mayúsculas', 'Ana@example.com'),
      ('local con espacio', 'ana maria@example.com'),
      ('local con más', 'ana+nostr@example.com'),
      ('punto inicial', '.ana@example.com'),
      ('punto final', 'ana.@example.com'),
      ('punto doble', 'ana..maria@example.com'),
      ('dominio sin punto', 'ana@localhost'),
      ('etiqueta vacía', 'ana@example..com'),
      ('guión al borde', 'ana@-example.com'),
      ('guión bajo en dominio', 'ana@exa_mple.com'),
      ('con puerto', 'ana@example.com:8443'),
      ('con ruta', 'ana@example.com/nostr'),
      ('IP', 'ana@192.168.0.1'),
      ('TLD de una letra', 'ana@example.c'),
      ('nip05 no string', 42),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, nip05) = invalidos[i];
      // Más nuevo que el válido: si entrara, lo pisaría.
      final ev = perfil(autor, nip05, ahora + 10 + i);
      final ok = await publicar(cAutor, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-05'), reason: nombre);
    }

    // El perfil válido sigue siendo el que se sirve.
    var r = await pedir(lector, 'perfil', {
      'kinds': [0],
      'authors': [autor.publica],
    });
    expect(r.eventos.map((e) => e['id']), [valido.id]);

    // nip05 vacío retira el identificador y reemplaza.
    final retirado = perfil(autor, '', ahora + 100);
    expect((await publicar(cAutor, retirado))[2], isTrue);
    r = await pedir(lector, 'perfil2', {
      'kinds': [0],
      'authors': [autor.publica],
    });
    expect(r.eventos.map((e) => e['id']), [retirado.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(5));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
