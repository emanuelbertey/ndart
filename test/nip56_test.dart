/// Test NIP-56 reportes kind 1984 por WebSocket: reporte de nota
/// (e con tipo + p), de perfil (p con tipo + L/l NIP-32) y de
/// blob (x+e+server) en vivo por `#p`/`#e`/`#x`; rechazos sin
/// guardar (sin p, sin tipo, tipo inventado, x sin e, p/e/x no
/// hex64, server no URL, l con namespace no declarado); el
/// contenido reportado sigue servido (sin moderación automática);
/// NIP-11 declara 56.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-56: reportes kind 1984 válidos e inválidos', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate(); // reportada
    final beto = NostrKeys.generate(); // reporta
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cMod = await rt.conectar();

    final nota =
        Event.create(ana, kind: 1, content: 'nota objetable', createdAt: ahora);
    expect((await publicar(cAna, nota))[2], isTrue);

    // El moderador escucha reportes sobre Ana en vivo.
    cMod.enviar([
      'REQ',
      'reportes',
      {
        'kinds': [1984],
        '#p': [ana.publicKey]
      }
    ]);
    expect((await cMod.siguiente())[0], 'EOSE');

    // 1) Reporte de nota: tipo en el e, p sin tipo (ejemplo spec).
    final rNota = Event.create(beto,
        kind: 1984,
        content: 'insulta al rey',
        tags: [
          ['e', nota.id, 'illegal'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, rNota))[2], isTrue);
    var vivo = await cMod.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[1], 'reportes');
    expect(vivo[2]['id'], rNota.id);
    print('en vivo reporte de nota: ${vivo[2]['tags']}');

    // 2) Reporte de perfil con L/l (ejemplo spec).
    final rPerfil = Event.create(beto,
        kind: 1984,
        content: '',
        tags: [
          ['p', ana.publicKey, 'impersonation'],
          ['L', 'social.nos.ontology'],
          ['l', 'NS-nud', 'social.nos.ontology'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, rPerfil))[2], isTrue);
    vivo = await cMod.siguiente();
    expect(vivo[2]['id'], rPerfil.id);
    print('en vivo reporte de perfil: ${vivo[2]['tags']}');

    // 3) Reporte de blob: x+e con tipo + server.
    final hash = 'a' * 64;
    final rBlob = Event.create(beto,
        kind: 1984,
        content: 'blob con malware',
        tags: [
          ['x', hash, 'malware'],
          ['e', nota.id, 'malware'],
          ['p', ana.publicKey],
          ['server', 'https://media.example/blob.bin'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cBeto, rBlob))[2], isTrue);
    vivo = await cMod.siguiente();
    expect(vivo[2]['id'], rBlob.id);
    cMod.enviar(['CLOSE', 'reportes']);

    // Filtros guardados #e / #x / #l.
    var r = await pedir(cMod, 'q-e', {
      'kinds': [1984],
      '#e': [nota.id]
    });
    expect(r.eventos.map((e) => e['id']), containsAll([rNota.id, rBlob.id]));
    expect(r.eventos, hasLength(2));
    r = await pedir(cMod, 'q-x', {
      'kinds': [1984],
      '#x': [hash]
    });
    expect(r.eventos.map((e) => e['id']), [rBlob.id]);
    r = await pedir(cMod, 'q-l', {
      'kinds': [1984],
      '#l': ['NS-nud']
    });
    expect(r.eventos.map((e) => e['id']), [rPerfil.id]);
    print('filtros #e/#x/#l: OK');

    // Sin moderación automática: la nota reportada sigue servida.
    r = await pedir(cMod, 'q-nota', {
      'ids': [nota.id]
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);

    // Rechazos: OK false y no se guardan.
    final invalidos = <(String, List<List<String>>)>[
      (
        'sin p',
        [
          ['e', nota.id, 'spam']
        ]
      ),
      (
        'sin tipo',
        [
          ['e', nota.id],
          ['p', ana.publicKey]
        ]
      ),
      (
        'tipo inventado',
        [
          ['p', ana.publicKey, 'feo']
        ]
      ),
      (
        'x sin e',
        [
          ['x', hash, 'malware'],
          ['p', ana.publicKey]
        ]
      ),
      (
        'p no hex64',
        [
          ['p', 'xyz', 'spam']
        ]
      ),
      (
        'e no hex64',
        [
          ['e', 'xyz', 'spam'],
          ['p', ana.publicKey]
        ]
      ),
      (
        'x no hex64',
        [
          ['x', 'xyz', 'malware'],
          ['e', nota.id],
          ['p', ana.publicKey]
        ]
      ),
      (
        'server no URL',
        [
          ['x', hash, 'malware'],
          ['e', nota.id],
          ['p', ana.publicKey],
          ['server', 'media.example']
        ]
      ),
      (
        'l namespace no declarado',
        [
          ['p', ana.publicKey, 'nudity'],
          ['l', 'NS-nud', 'otra.ontologia']
        ]
      ),
    ];
    var t = ahora + 10;
    for (final (nombre, tags) in invalidos) {
      final ev = Event.create(beto,
          kind: 1984, content: nombre, tags: tags, createdAt: t++);
      final ok = await publicar(cBeto, ev);
      print('rechazo $nombre: $ok');
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-56'), reason: nombre);
    }
    r = await pedir(cMod, 'q-todos', {
      'kinds': [1984],
      'authors': [beto.publicKey]
    });
    expect(r.eventos, hasLength(3),
        reason: 'solo los 3 reportes válidos quedaron guardados');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(56));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
