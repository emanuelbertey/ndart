/// Test NIP-30 por WebSocket: emoji custom en set 30030, nota
/// kind 1 con dos `:shortcode:` (uno con dirección del set),
/// perfil kind 0 y comentario kind 1111 con tag `emoji`, todo
/// en vivo y por REQ; `:shortcode:` sin tag es texto y entra.
/// Rechazos sin guardar: shortcode con punto/vacío, sin URL,
/// URL ftp/sin host/con espacio, set que no es 30030/pubkey
/// no hex/sin `d`, quinto elemento y shortcode repetido;
/// kind 0 roto no pisa el perfil válido. NIP-11 declara 30
/// (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-30: emoji custom kind 0/1/1111/30030', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final lector = await rt.conectar();

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [0, 1, 1111, 30030]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    // Set de emojis de Beto (30030, NIP-51) con dos ítems.
    final set = Event.create(beto,
        kind: 30030,
        content: '',
        tags: [
          ['d', 'mates'],
          ['emoji', 'mate', 'https://ejemplo.test/mate.png'],
          ['emoji', 'termo-2', 'https://ejemplo.test/termo.png'],
        ],
        createdAt: ahora);
    expect((await publicar(cBeto, set))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], set.id);

    // Nota de Ana: un emoji del set (con su dirección 30030)
    // y otro suelto, como en el ejemplo de la spec.
    final nota = Event.create(ana,
        kind: 1,
        content: 'hola :mate: y :wave_2:',
        tags: [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/mate.png',
            '30030:${beto.publicKey}:mates'
          ],
          ['emoji', 'wave_2', 'https://ejemplo.test/wave.gif'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, nota))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], nota.id);

    // Perfil kind 0: el name lleva :shortcode: y su tag.
    final perfil = Event.create(beto,
        kind: 0,
        content: jsonEncode({'name': 'Beto :soapbox:'}),
        tags: [
          ['emoji', 'soapbox', 'https://ejemplo.test/soapbox.png']
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, perfil))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], perfil.id);

    // Comentario kind 1111 sobre una URL externa, con emoji.
    final comentario = Event.create(ana,
        kind: 1111,
        content: 'qué lindo :mate:',
        tags: [
          ['I', 'https://ejemplo.test/mate'],
          ['K', 'web'],
          ['i', 'https://ejemplo.test/mate'],
          ['k', 'web'],
          ['emoji', 'mate', 'https://ejemplo.test/mate.png'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, comentario))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], comentario.id);
    lector.enviar(['CLOSE', 'vivo']);
    print('en vivo: set 30030, nota, perfil y comentario');

    // `:shortcode:` sin tag es texto común: entra igual.
    final texto = Event.create(ana,
        kind: 1,
        content: 'a las 12:30: vemos :inventado:',
        createdAt: ahora + 4);
    expect((await publicar(cAna, texto))[2], isTrue);

    var r = await pedir(lector, 'q-todo', {
      'kinds': [0, 1, 1111, 30030]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {set.id, nota.id, perfil.id, comentario.id, texto.id});
    r = await pedir(lector, 'q-set', {
      'kinds': [30030],
      '#d': ['mates']
    });
    expect(r.eventos.map((e) => e['id']), [set.id]);

    // Rechazos: OK false invalid ... NIP-30 y no se guardan.
    final invalidos = <(String, List<List<String>>)>[
      (
        'shortcode con punto',
        [
          ['emoji', 'ma.te', 'https://ejemplo.test/m.png']
        ]
      ),
      (
        'shortcode vacío',
        [
          ['emoji', '', 'https://ejemplo.test/m.png']
        ]
      ),
      (
        'sin URL',
        [
          ['emoji', 'mate']
        ]
      ),
      (
        'URL ftp',
        [
          ['emoji', 'mate', 'ftp://ejemplo.test/m.png']
        ]
      ),
      (
        'URL sin host',
        [
          ['emoji', 'mate', 'https:///m.png']
        ]
      ),
      (
        'URL con espacio',
        [
          ['emoji', 'mate', 'https://ejemplo.test/m m.png']
        ]
      ),
      (
        'set no 30030',
        [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/m.png',
            '30023:${beto.publicKey}:mates'
          ]
        ]
      ),
      (
        'set pubkey no hex',
        [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/m.png',
            '30030:no-es-hex:mates'
          ]
        ]
      ),
      (
        'set sin d',
        [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/m.png',
            '30030:${beto.publicKey}'
          ]
        ]
      ),
      (
        'quinto elemento',
        [
          ['emoji', 'mate', 'https://ejemplo.test/m.png', '', 'extra']
        ]
      ),
      (
        'shortcode repetido',
        [
          ['emoji', 'mate', 'https://ejemplo.test/a.png'],
          ['emoji', 'mate', 'https://ejemplo.test/b.png'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final ev = Event.create(ana,
          kind: 1,
          content: ':mate:',
          tags: invalidos[i].$2,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: invalidos[i].$1);
      expect(ok[3], contains('NIP-30'), reason: invalidos[i].$1);
      print('rechazo ${invalidos[i].$1}: ${ok[3]}');
    }

    // Kind 0 con emoji roto no pisa el perfil válido de Beto.
    final perfilRoto = Event.create(beto,
        kind: 0,
        content: jsonEncode({'name': 'Beto :soapbox:'}),
        tags: [
          ['emoji', 'soapbox', 'no-es-url']
        ],
        createdAt: ahora + 30);
    final ok = await publicar(cBeto, perfilRoto);
    expect(ok[2], isFalse);
    expect(ok[3], contains('NIP-30'));

    r = await pedir(lector, 'q-final', {
      'kinds': [0, 1]
    });
    expect(
        r.eventos.map((e) => e['id']).toSet(), {nota.id, texto.id, perfil.id});
    print('guardados solo los válidos: nota, texto y perfil');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(30));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
