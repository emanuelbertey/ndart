/// NIP-08: menciones legadas `#[index]` (deprecado en favor de
/// NIP-27). Extracción/reemplazo de cliente: válido solo si el
/// index apunta a un tag `e`/`p` con valor hex64; fuera de
/// rango, tag de otro tipo, ceros a la izquierda o index enorme
/// quedan texto normal, sin reemplazo (spec). Creador: reusar
/// tag igual sin duplicar. Por WebSocket: nota con `#[0]`/`#[1]`
/// en vivo y por `#p`/`#e`, y menciones inválidas como texto
/// libre que el relay guarda tal cual. NIP-11 declara 8.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/legacy_mentions.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  const pub =
      '27866e9d854c78ae625b867eefdfa9580434bc3e675be08d2acb526610d96fbe';
  const otra =
      '79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';

  test('extracción, reemplazo y creador', () {
    final tags = <List<String>>[
      ['p', pub],
      ['t', 'tema'],
      ['e', otra],
    ];
    const texto = 'hola #[0], mirá #[2] y otra vez #[0]';
    final menciones = extractLegacyMentions(texto, tags);
    expect(menciones.map((m) => (m.tagIndex, m.type, m.value)),
        [(0, 'p', pub), (2, 'e', otra), (0, 'p', pub)]);
    expect(
        texto.substring(menciones.first.start, menciones.first.end), '#[0]');
    expect(
        replaceLegacyMentions(
            texto, tags, (m) => '@${m.value.substring(0, 4)}'),
        'hola @2786, mirá @79be y otra vez @2786');

    // Lo inválido no se reemplaza: fuera de rango, tag t, valor
    // no hex64, ceros a la izquierda, index enorme, formas que
    // no son la notación.
    final tagsMal = <List<String>>[
      ['p', 'no-es-hex'],
      ['t', 'tema'],
    ];
    for (final libre in [
      'fuera #[9]',
      'tag t #[1]',
      'valor malo #[0]',
      'cero #[01]',
      'enorme #[999999999999]',
      'negativo #[-1]',
      'vacío #[]',
      'espacio #[ 0]',
      'sin cerrar #[0',
    ]) {
      expect(extractLegacyMentions(libre, tagsMal), isEmpty, reason: libre);
      expect(replaceLegacyMentions(libre, tagsMal, (_) => '@x'), libre,
          reason: libre);
    }
    // El #[1] sobre tags buenos también es tag t: texto libre.
    expect(extractLegacyMentions('tema #[1]', tags), isEmpty);

    // Creador: agrega al final, reusa el igual sin duplicar y
    // no muta la lista recibida.
    final nuevo = legacyMention(tags, 'p', otra);
    expect(nuevo.text, '#[3]');
    expect(nuevo.tags.last, ['p', otra]);
    expect(tags, hasLength(3));
    final reusado = legacyMention(tags, 'p', pub);
    expect(reusado.text, '#[0]');
    expect(reusado.tags, tags);
    expect(() => legacyMention(tags, 't', pub), throwsArgumentError);
    expect(() => legacyMention(tags, 'p', 'xyz'), throwsArgumentError);
  });

  test('NIP-08 por WebSocket: mención válida y texto libre', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final autor = NostrKeys.generate();
    final mencionado = NostrKeys.generate();
    final lector = await rt.conectar();
    final cAutor = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    // Nota citada primero, para mencionarla con #[1] e.
    final citada = Event.create(mencionado,
        kind: 1, content: 'nota citada', createdAt: ahora);
    expect((await publicar(cAutor, citada))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], citada.id);

    var tags = <List<String>>[];
    final mPub = legacyMention(tags, 'p', mencionado.publicKey);
    tags = mPub.tags;
    final mEv = legacyMention(tags, 'e', citada.id);
    tags = mEv.tags;
    final nota = Event.create(autor,
        kind: 1,
        content: 'hola ${mPub.text}, mirá ${mEv.text}',
        tags: tags,
        createdAt: ahora + 1);
    expect(nota.content, 'hola #[0], mirá #[1]');
    expect((await publicar(cAutor, nota))[2], isTrue);
    final m = await lector.siguiente();
    expect(m[2]['id'], nota.id);
    expect(m[2]['content'], nota.content);
    var r = await pedir(lector, 'por-p', {
      '#p': [mencionado.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);
    r = await pedir(lector, 'por-e', {
      '#e': [citada.id]
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);

    // Menciones inválidas: texto libre, entran y se guardan tal
    // cual; el relay no rechaza por NIP-08.
    final libre = Event.create(autor,
        kind: 1,
        content: 'esto #[9] y #[0] no mencionan a nadie',
        tags: [
          ['t', 'tema']
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAutor, libre))[2], isTrue);
    expect((await lector.siguiente())[2]['content'], libre.content);
    lector.enviar(['CLOSE', 'vivo']);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(8));
  });
}
