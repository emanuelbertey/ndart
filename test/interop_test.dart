/// Interoperabilidad: un evento real de ejemplo de rust-nostr
/// (referencia en ../referencia) tiene que validar con nuestro
/// id + firma BIP-340 propios.
import 'package:ndart/event.dart';
import 'package:test/test.dart';

void main() {
  test('evento de ejemplo de rust-nostr valida acá', () {
    final evento = Event(
      id: '2be17aa3031bdcb006f0fce80c146dea9c1c0268b0af2398bb673365c6444d45',
      pubkey:
          'f86c44a2de95d9149b51c6a29afeabba264c18e2fa7c49de93424a0c56947785',
      createdAt: 1640839235,
      kind: 4,
      tags: const [
        [
          'p',
          '13adc511de7e1cfcf1c6b7f6365fb5a03442d7bcacf565ea57fa7770912c023d'
        ],
      ],
      content: 'uRuvYr585B80L6rSJiHocw==?iv=oh6LVqdsYYol3JfFnXTbPA==',
      sig:
          'a5d9290ef9659083c490b303eb7ee41356d8778ff19f2f91776c8dc4443388a64ffcf336e61af4c25c05ac3ae952d1ced889ed655b67790891222aaa15b99fdd',
    );
    expect(evento.validate(), isNull);
  });
}
