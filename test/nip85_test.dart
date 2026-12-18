/// Test NIP-85 por WebSocket: aserciones de confianza
/// 30382 (usuario, rank/followers/temas `t` libres + hint
/// `p`), 30383 (evento), 30384 (direccionable) y 30385
/// (identificador NIP-73 con su `k`), reemplazo por
/// proveedor+kind+`d`, filtros `#d`/`#p`/`#k`, y proveedores
/// 10040 públicos (dos para el mismo resultado) y privados
/// cifrados NIP-44. Rechazos sin guardar: sin `d`/sujeto mal
/// formado, rank fuera de 0-100, resultado de otro kind,
/// duplicado, sin resultado, hint `p` ajeno o http, 30385
/// sin `k` o con `k` que no coincide, 10040 con kind/tag
/// malo, pubkey/relay malos, duplicada o lista en texto
/// plano. NIP-11 declara 85 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-85: aserciones 30382-30385 y proveedores 10040', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final proveedor = NostrKeys.generate();
    final otroProveedor = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cProv = await rt.conectar();
    final cAna = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [30382, 30383, 30384, 30385, 10040]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 30382: ejemplo de la spec (rank 89) + followers, horas
    // activas, temas comunes t como string libre (no hashtag
    // NIP-24) e hint p al relay de la usuaria.
    final sobreAna = Event.create(proveedor,
        kind: 30382,
        content: '',
        tags: [
          ['d', ana.publicKey],
          ['p', ana.publicKey, 'wss://relay.example.com'],
          ['rank', '89'],
          ['followers', '1234'],
          ['active_hours_start', '9'],
          ['active_hours_end', '24'],
          ['t', 'Bitcoin'],
          ['t', 'open source'],
        ],
        createdAt: ahora);
    expect((await publicar(cProv, sobreAna))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], sobreAna.id);

    // Reemplazo: mismo proveedor+kind+d, rank nuevo; el
    // viejo deja de servirse.
    final sobreAnaV2 = Event.create(proveedor,
        kind: 30382,
        content: '',
        tags: [
          ['d', ana.publicKey],
          ['rank', '91'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cProv, sobreAnaV2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], sobreAnaV2.id);

    // 30383 sobre una nota, 30384 sobre un artículo
    // direccionable, 30385 sobre un ISBN (NIP-73).
    final nota = Event.create(ana,
        kind: 1, content: 'nota calificada', createdAt: ahora + 2);
    expect((await publicar(cAna, nota))[2], isTrue);
    final sobreNota = Event.create(proveedor,
        kind: 30383,
        content: '',
        tags: [
          ['d', nota.id],
          ['e', nota.id],
          ['rank', '70'],
          ['comment_cnt', '3'],
          ['zap_amount', '2100'],
        ],
        createdAt: ahora + 3);
    final coordenada = '30023:${ana.publicKey}:mi-articulo';
    final sobreArticulo = Event.create(proveedor,
        kind: 30384,
        content: '',
        tags: [
          ['d', coordenada],
          ['a', coordenada, 'wss://relay.example.com'],
          ['rank', '55'],
          ['reaction_cnt', '8'],
        ],
        createdAt: ahora + 4);
    final sobreLibro = Event.create(proveedor,
        kind: 30385,
        content: '',
        tags: [
          ['d', 'isbn:9783161484100'],
          ['k', 'isbn'],
          ['rank', '80'],
          ['comment_cnt', '2'],
        ],
        createdAt: ahora + 5);
    for (final ev in [sobreNota, sobreArticulo, sobreLibro]) {
      expect((await publicar(cProv, ev))[2], isTrue, reason: '${ev.kind}');
      expect((await cLector.siguiente())[2]['id'], ev.id);
    }
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: 30382 x2 (reemplazo), 30383, 30384, 30385');

    // 10040 público: dos proveedores para 30382:rank (como
    // el ejemplo de la spec) y uno para zap_amt_sent.
    final proveedores = Event.create(ana,
        kind: 10040,
        content: '',
        tags: [
          ['30382:rank', proveedor.publicKey, 'wss://nip85.example.com'],
          ['30382:rank', otroProveedor.publicKey, 'wss://otro.example.com'],
          [
            '30382:zap_amt_sent',
            proveedor.publicKey,
            'wss://nip85.example.com'
          ],
          ['30385:rank', proveedor.publicKey, 'wss://nip85.example.com'],
        ],
        createdAt: ahora + 6);
    expect((await publicar(cAna, proveedores))[2], isTrue);

    // 10040 privado de otro usuario: lista cifrada NIP-44 a
    // su propia clave, sin tags públicos.
    final listaPrivada = jsonEncode([
      ['30383:rank', proveedor.publicKey, 'wss://nip85.example.com'],
    ]);
    final privado = Event.create(otroProveedor,
        kind: 10040,
        content: encryptForNip44(
            listaPrivada, otroProveedor.privateKey, otroProveedor.publicKey),
        createdAt: ahora + 7);
    expect((await publicar(cProv, privado))[2], isTrue);

    // REQ: solo la aserción vigente sobre Ana; filtros por
    // #d (sujeto), #p (hint) y #k (tipo NIP-73 de 30385).
    var r = await pedir(cLector, 'q1', {
      'kinds': [30382],
      '#d': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [sobreAnaV2.id]);
    r = await pedir(cLector, 'q2', {
      'kinds': [30383, 30384, 30385]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {sobreNota.id, sobreArticulo.id, sobreLibro.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [30385],
      '#k': ['isbn']
    });
    expect(r.eventos.map((e) => e['id']), [sobreLibro.id]);
    r = await pedir(cLector, 'q4', {
      'kinds': [10040],
      'authors': [ana.publicKey, otroProveedor.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {proveedores.id, privado.id});
    final servidoPrivado = r.eventos.firstWhere((e) => e['id'] == privado.id);
    expect(
        decryptFromNip44(servidoPrivado['content'] as String,
            otroProveedor.privateKey, otroProveedor.publicKey),
        listaPrivada);
    print('REQ: reemplazo vigente, #d/#k exactos, 10040 '
        'público y privado descifra');

    // Forma inválida: no entra ni se guarda.
    final invalidos = <(String, int, List<List<String>>, String)>[
      (
        '30382 sin d',
        30382,
        [
          ['rank', '1']
        ],
        ''
      ),
      (
        '30382 d no hex',
        30382,
        [
          ['d', 'ana'],
          ['rank', '1']
        ],
        ''
      ),
      (
        'rank 101',
        30382,
        [
          ['d', ana.publicKey],
          ['rank', '101']
        ],
        ''
      ),
      (
        'rank no entero',
        30382,
        [
          ['d', ana.publicKey],
          ['rank', 'ochenta']
        ],
        ''
      ),
      (
        'followers duplicado',
        30382,
        [
          ['d', ana.publicKey],
          ['followers', '1'],
          ['followers', '2']
        ],
        ''
      ),
      (
        'followers en 30383',
        30383,
        [
          ['d', nota.id],
          ['followers', '1']
        ],
        ''
      ),
      (
        'sin resultado',
        30382,
        [
          ['d', ana.publicKey],
          ['alt', 'aserción']
        ],
        ''
      ),
      (
        'p de otro sujeto',
        30382,
        [
          ['d', ana.publicKey],
          ['p', proveedor.publicKey],
          ['rank', '1']
        ],
        ''
      ),
      (
        'hint p http',
        30382,
        [
          ['d', ana.publicKey],
          ['p', ana.publicKey, 'https://relay.example.com'],
          ['rank', '1']
        ],
        ''
      ),
      (
        'horas activas 25',
        30382,
        [
          ['d', ana.publicKey],
          ['active_hours_start', '25']
        ],
        ''
      ),
      (
        '30384 coordenada kind 1',
        30384,
        [
          ['d', '1:${ana.publicKey}:x'],
          ['rank', '1']
        ],
        ''
      ),
      (
        '30385 sin k',
        30385,
        [
          ['d', 'isbn:9783161484100'],
          ['rank', '1']
        ],
        ''
      ),
      (
        '30385 k no coincide',
        30385,
        [
          ['d', 'isbn:9783161484100'],
          ['k', 'web'],
          ['rank', '1']
        ],
        ''
      ),
      (
        '30385 d no normalizado',
        30385,
        [
          ['d', 'https://EXAMPLE.com/pagina#frag'],
          ['k', 'web'],
          ['rank', '1']
        ],
        ''
      ),
      (
        '10040 kind malo',
        10040,
        [
          ['30386:rank', proveedor.publicKey, 'wss://x.example.com']
        ],
        ''
      ),
      (
        '10040 tag de otro kind',
        10040,
        [
          ['30383:followers', proveedor.publicKey, 'wss://x.example.com']
        ],
        ''
      ),
      (
        '10040 pubkey no hex',
        10040,
        [
          ['30382:rank', 'proveedor', 'wss://x.example.com']
        ],
        ''
      ),
      (
        '10040 relay http',
        10040,
        [
          ['30382:rank', proveedor.publicKey, 'https://x.example.com']
        ],
        ''
      ),
      (
        '10040 sin relay',
        10040,
        [
          ['30382:rank', proveedor.publicKey]
        ],
        ''
      ),
      (
        '10040 duplicada',
        10040,
        [
          ['30382:rank', proveedor.publicKey, 'wss://x.example.com'],
          ['30382:rank', proveedor.publicKey, 'wss://x.example.com'],
        ],
        ''
      ),
      (
        '10040 lista en texto plano',
        10040,
        [],
        listaPrivada,
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, tags, content) = invalidos[i];
      final ev = Event.create(proveedor,
          kind: kind, content: content, tags: tags, createdAt: ahora + 20 + i);
      final ok = await publicar(cProv, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-85'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q5', {
      'kinds': [30382, 30383, 30384, 30385, 10040]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      sobreAnaV2.id,
      sobreNota.id,
      sobreArticulo.id,
      sobreLibro.id,
      proveedores.id,
      privado.id,
    });
    print('guardados solo los 6 válidos vigentes');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(85));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
