/// Test NIP-69 por WebSocket: orden P2P kind 38383 (ejemplo
/// de la spec completo en vivo, orden buy con rango fa y pm
/// por comas, reemplazo por autor+kind+d al pasar a success,
/// REQ por #f/#k/#s/#y/#z). Rechazos sin guardar ni pisar lo
/// válido: content no vacío, falta/duplicado de obligatorio,
/// k/s/z fuera de enum, f no ISO, amt/fa/premium/bond no
/// numéricos, rango fa invertido, pm vacío/repetido,
/// expiration anterior a expires_at, source/rating/g mal
/// formados. NIP-11 declara 69 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-69: orden P2P 38383', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final lector = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    List<List<String>> base() => [
          ['d', 'orden-1'],
          ['k', 'sell'],
          ['f', 'VES'],
          ['s', 'pending'],
          ['amt', '0'],
          ['fa', '100'],
          ['pm', 'face to face', 'bank transfer'],
          ['premium', '1'],
          [
            'rating',
            '{"total_reviews":1,"total_rating":3.0,'
                '"last_rating":3,"max_rate":5,"min_rate":1}'
          ],
          ['source', 'https://t.me/p2plightning/xxxxxxx'],
          ['network', 'mainnet'],
          ['layer', 'lightning'],
          ['name', 'Nakamoto'],
          ['g', 'u4pruydqqvj'],
          ['bond', '0'],
          ['expires_at', '${ahora + 3600}'],
          ['expiration', '${ahora + 7200}'],
          ['y', 'lnp2pbot'],
          ['z', 'order'],
        ];

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [38383]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec, en vivo.
    final cAna = await rt.conectar();
    final ejemplo = Evento.crear(ana,
        kind: 38383, content: '', tags: base(), createdAt: ahora);
    final okEjemplo = await publicar(cAna, ejemplo);
    expect(okEjemplo[2], isTrue, reason: '$okEjemplo');
    var m = await lector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], ejemplo.id);
    expect(m[2]['tags'], contains(equals(['z', 'order'])));

    // Buy con rango fa, pm separado por comas (texto de la
    // spec) y premium negativo, sin opcionales.
    final compra = Evento.crear(ana,
        kind: 38383,
        content: '',
        tags: [
          ['d', 'orden-2'],
          ['k', 'buy'],
          ['f', 'ARS'],
          ['s', 'pending'],
          ['amt', '50000'],
          ['fa', '1000', '5000.50'],
          ['pm', 'transferencia, efectivo'],
          ['premium', '-0.5'],
          ['network', 'signet'],
          ['layer', 'onchain'],
          ['expires_at', '${ahora + 3600}'],
          ['expiration', '${ahora + 3600}'],
          ['y', 'mostro'],
          ['z', 'order'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, compra))[2], isTrue);
    m = await lector.siguiente();
    expect(m[2]['id'], compra.id);
    lector.enviar(['CLOSE', 'vivo']);
    print('en vivo: ejemplo spec y buy con rango fa');

    // Reemplazo direccionable: misma d, estado success pisa
    // al pending.
    final tagsSuccess = base();
    tagsSuccess[3] = ['s', 'success'];
    final success = Evento.crear(ana,
        kind: 38383, content: '', tags: tagsSuccess, createdAt: ahora + 2);
    expect((await publicar(cAna, success))[2], isTrue);

    var r = await pedir(lector, 'q1', {
      'kinds': [38383],
      '#f': ['VES']
    });
    expect(r.eventos.map((e) => e['id']), [success.id]);
    r = await pedir(lector, 'q2', {
      'kinds': [38383],
      '#k': ['buy'],
      '#s': ['pending'],
      '#y': ['mostro'],
      '#z': ['order']
    });
    expect(r.eventos.map((e) => e['id']), [compra.id]);
    print('REQ #f solo success (reemplazó); #k/#s/#y/#z la buy');

    // Forma inválida: no entra, no se guarda, no pisa.
    List<List<String>> con(String nombre, List<String>? tag) => [
          for (final t in base())
            if (t[0] != nombre) t,
          if (tag != null) tag,
        ];
    final invalidos = <(String, List<List<String>>, String)>[
      ('sin d', con('d', null), ''),
      (
        'd duplicado',
        [
          ...base(),
          ['d', 'otra']
        ],
        ''
      ),
      ('sin expiration', con('expiration', null), ''),
      ('k fuera de enum', con('k', ['k', 'hold']), ''),
      ('f minúscula', con('f', ['f', 'ves']), ''),
      ('s fuera de enum', con('s', ['s', 'open']), ''),
      ('amt decimal', con('amt', ['amt', '1.5']), ''),
      ('amt negativo', con('amt', ['amt', '-1']), ''),
      ('fa cero', con('fa', ['fa', '0']), ''),
      ('fa rango invertido', con('fa', ['fa', '500', '100']), ''),
      ('fa tres montos', con('fa', ['fa', '1', '2', '3']), ''),
      ('pm vacío', con('pm', ['pm', '']), ''),
      ('pm coma vacía', con('pm', ['pm', 'cash,,bank']), ''),
      ('pm repetido', con('pm', ['pm', 'Cash', 'cash']), ''),
      ('premium texto', con('premium', ['premium', 'alto']), ''),
      ('network mayúscula', con('network', ['network', 'Mainnet']), ''),
      ('z no order', con('z', ['z', 'trade']), ''),
      (
        'expiration antes que expires_at',
        con('expiration', ['expiration', '${ahora + 60}']),
        ''
      ),
      ('source no URL', con('source', ['source', 't.me/x']), ''),
      ('rating no JSON', con('rating', ['rating', 'bueno']), ''),
      ('rating negativo', con('rating', ['rating', '{"a":-1}']), ''),
      ('g no geohash', con('g', ['g', 'a!']), ''),
      ('bond decimal', con('bond', ['bond', '0.5']), ''),
      ('content no vacío', base(), 'vendo sats'),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags, content) = invalidos[i];
      final ev = Evento.crear(ana,
          kind: 38383, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-69'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(lector, 'q3', {
      'kinds': [38383]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {success.id, compra.id});
    print('guardadas solo las 2 válidas, success sin pisar');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(69));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
