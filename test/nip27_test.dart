/// NIP-27: referencias `nostr:` en el texto (ejemplo de la
/// spec: `hello nostr:nprofile1…` con tag `p`), extracción con
/// puntuación pegada, tags `p`/`q` sugeridos sin repetir,
/// reemplazo para el cliente lector y lo que no es referencia
/// (código pelado sin `nostr:`, checksum tocado, `nsec`, letra
/// pegada). Por WebSocket: nota que menciona con tags en vivo y
/// por `#p`, cita `nevent` por `#q`, mención sin tags (vale, no
/// notifica), mención inválida como texto libre y artículo
/// 30023 con mención. NIP-11 declara 27 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/nip21.dart';
import 'package:ndart/referencias_texto.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  const pub =
      '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';
  const otra =
      '79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';

  test('ejemplo de la spec y extracción', () {
    // El ejemplo de referencia/nips/27.md: nprofile de mattn con
    // su tag p.
    const texto = 'hello '
        'nostr:nprofile1qqszclxx9f5haga8sfjjrulaxncvkfekj097t6f3pu65f86rvg49ehqj6f9dh';
    final refs = extraerReferencias(texto);
    expect(refs, hasLength(1));
    expect(refs.single.entidad.tipo, 'nprofile');
    expect(refs.single.entidad.especial,
        '2c7cc62a697ea3a7826521f3fd34f0cb273693cbe5e9310f35449f43622a5cdc');
    expect(
        texto.substring(refs.single.inicio, refs.single.fin), refs.single.uri);
    expect(tagsParaReferencias(texto), [
      ['p', refs.single.entidad.especial]
    ]);

    // Puntuación y paréntesis pegados no entran en la URI; dos
    // menciones al mismo perfil no duplican el tag.
    final conPuntos = 'hola (${uriNpub(pub)}), y otra vez ${uriNpub(pub)}.';
    expect(extraerReferencias(conPuntos), hasLength(2));
    expect(tagsParaReferencias(conPuntos), [
      ['p', pub]
    ]);
    expect(
        reemplazarReferencias(
            conPuntos, (r) => '@${r.entidad.especial.substring(0, 4)}'),
        'hola (@3bf0), y otra vez @3bf0.');

    // Citas: note pelado, nevent con relay+autor, naddr como
    // coordenada q, nrelay sin tag.
    final cita = 'mirá ${uriNote(otra)} y '
        '${uriNevent(pub, relays: ['wss://r.x.com'], authorHex: otra, kind: 1)} '
        'y ${uriNaddr('mi-articulo', pub, 30023)} y '
        '${uriNostr(encodeNrelay('wss://r.x.com'))}';
    expect(extraerReferencias(cita).map((r) => r.entidad.tipo),
        ['note', 'nevent', 'naddr', 'nrelay']);
    expect(tagsParaReferencias(cita), [
      ['q', otra],
      ['q', pub, 'wss://r.x.com', otra],
      ['q', '30023:$pub:mi-articulo'],
    ]);
  });

  test('lo que no es referencia queda texto libre', () {
    const nsec =
        'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5';
    for (final texto in [
      'sin menciones',
      'código pelado ${encodeNpub(pub)} sin prefijo',
      'checksum tocado ${uriNpub(pub)}q',
      'privada nostr:$nsec nunca',
      'pegado x${uriNpub(pub)}',
      'nostr:npub1ejemplo',
      'nostr:',
    ]) {
      expect(extraerReferencias(texto), isEmpty, reason: texto);
      expect(tagsParaReferencias(texto), isEmpty, reason: texto);
      expect(reemplazarReferencias(texto, (_) => '@x'), texto, reason: texto);
    }
  });

  test('NIP-27 por WebSocket: mención, cita y texto libre', () async {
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

    // Mención con tags sugeridos: en vivo y por #p.
    final textoMencion = 'hola ${uriNprofile(mencionado.publicKey)} !';
    final mencion = Event.create(autor,
        kind: 1,
        content: textoMencion,
        tags: tagsParaReferencias(textoMencion),
        createdAt: ahora);
    expect((await publicar(cAutor, mencion))[2], isTrue);
    var m = await lector.siguiente();
    expect(m[2]['id'], mencion.id);
    expect(m[2]['tags'], [
      ['p', mencionado.publicKey]
    ]);
    var r = await pedir(lector, 'por-p', {
      '#p': [mencionado.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [mencion.id]);

    // Cita a la nota anterior con q: se sirve por #q.
    final textoCita =
        'esto ${uriNevent(mencion.id, authorHex: autor.publicKey, kind: 1)}';
    final cita = Event.create(mencionado,
        kind: 1,
        content: textoCita,
        tags: tagsParaReferencias(textoCita),
        createdAt: ahora + 1);
    expect((await publicar(cAutor, cita))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], cita.id);
    r = await pedir(lector, 'por-q', {
      '#q': [mencion.id]
    });
    expect(r.eventos.map((e) => e['id']), [cita.id]);

    // Mención sin tags: vale igual, pero no notifica (#p no la
    // trae) — la spec lo deja a elección del cliente.
    final sinTags = Event.create(autor,
        kind: 1,
        content: 'sin avisar ${uriNpub(mencionado.publicKey)}',
        createdAt: ahora + 2);
    expect((await publicar(cAutor, sinTags))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], sinTags.id);
    r = await pedir(lector, 'por-p-2', {
      '#p': [mencionado.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [mencion.id]);

    // Mención inválida: texto libre, entra y se guarda tal cual.
    final invalida = Event.create(autor,
        kind: 1,
        content: 'esto nostr:npub1ejemplo no es mención',
        createdAt: ahora + 3);
    expect((await publicar(cAutor, invalida))[2], isTrue);
    m = await lector.siguiente();
    expect(m[2]['content'], invalida.content);
    lector.enviar(['CLOSE', 'vivo']);

    // También en un artículo 30023 (content legible, spec).
    final textoArticulo = 'gracias ${uriNpub(mencionado.publicKey)}';
    final articulo = Event.create(autor,
        kind: 30023,
        content: textoArticulo,
        tags: [
          ['d', 'con-mencion'],
          ...tagsParaReferencias(textoArticulo),
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAutor, articulo))[2], isTrue);
    r = await pedir(lector, 'articulo', {
      'kinds': [30023],
      '#p': [mencionado.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [articulo.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(27));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
