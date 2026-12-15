// NIP-90, kind 5050: a Data Vending Machine job request.
//
// A customer asks a provider (a "data vending machine")
// to do a job: kind 5000-5999 is the request, kind
// request + 1000 (here 6050) is the result, and kind 7000
// is feedback about the job. Kind 5050 is text generation.
// The request data rides in tags: `i` is the input with
// its type (`text`, `url`, `event` or `job`), `output` is
// the wanted MIME type, `bid` caps what the customer will
// pay in millisats, `relays` says where to answer and `p`
// names a preferred provider. Unencrypted, the request
// content stays empty.
//
// This example builds a request, a payment-required
// feedback and the result, and checks all three with the
// same validation the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip90/kind5050.dart

import 'package:ndart/claves.dart';
import 'package:ndart/dvm.dart';
import 'package:ndart/evento.dart';

void main() {
  final customer = ClavesNostr.generar();
  final provider = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The job request: generate text from this prompt, at
  // most 10000 millisats, answer on this relay.
  final request =
      Evento.crear(customer, kind: 5050, content: '', createdAt: now, tags: [
    ['i', 'Write a haiku about relays', 'text'],
    ['output', 'text/plain'],
    ['bid', '10000'],
    ['relays', 'wss://relay.example.com'],
    ['p', provider.publica],
  ]);
  print('request valid: ${motivoDvmInvalido(request) == null}');

  // The provider answers with feedback first: payment is
  // required before it starts, so the amount is mandatory.
  final feedback = Evento.crear(provider,
      kind: 7000,
      content: '',
      createdAt: now + 10,
      tags: [
        ['status', 'payment-required'],
        ['e', request.id],
        ['p', customer.publica],
        ['amount', '5000'],
      ]);
  print('feedback valid: ${motivoDvmInvalido(feedback) == null}');

  // The result is kind 5050 + 1000 = 6050, with the payload
  // in content and single `e`/`p` tags back to the request
  // and the customer.
  final result = Evento.crear(provider,
      kind: 6050,
      content: 'Events flow like rain / '
          'a relay keeps what it can / '
          'signatures hold fast',
      createdAt: now + 20,
      tags: [
        ['e', request.id],
        ['p', customer.publica],
        ['i', 'Write a haiku about relays', 'text'],
        ['amount', '5000'],
      ]);
  print('result valid: ${motivoDvmInvalido(result) == null}');

  // A request with data in content instead of tags is
  // rejected: unencrypted, the data goes in `i`/`param`.
  final malformed = Evento.crear(customer,
      kind: 5050,
      content: 'Write a haiku about relays',
      createdAt: now + 30,
      tags: [
        ['i', 'Write a haiku about relays', 'text'],
      ]);
  print('content in request: ${motivoDvmInvalido(malformed)}');
}
