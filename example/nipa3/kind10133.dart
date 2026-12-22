// NIP-A3, kind 10133: payto payment destinations.
//
// A kind 10133 event (replaceable per author) declares
// where its author can be paid, on any network or
// platform, with `payto` tags of three elements: the tag
// name, a lowercase type and the address exactly as that
// network uses it. The same type may repeat with
// different addresses (two bitcoin wallets), but an
// exactly repeated pair is rejected. A kind 10133 with
// no `payto` tags is the emptied list: it replaces the
// previous one and withdraws every destination.
//
// This example builds a destination list, an emptied
// list and a malformed one, and checks all three with
// the same validation the relay runs.
//
// Run it from the package root:
//
//   dart run example/nipa3/kind10133.dart

import 'package:ndart/keys.dart';
import 'package:ndart/payment_target.dart';
import 'package:ndart/event.dart';

void main() {
  final author = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // One destination per network; bitcoin appears twice
  // with different addresses, which is allowed.
  final destinations = Event.create(
    author,
    kind: 10133,
    content: '',
    createdAt: now,
    tags: [
      ['payto', 'bitcoin', 'bc1qexamplefirst'],
      ['payto', 'bitcoin', 'bc1qexamplesecond'],
      ['payto', 'lightning', 'ana@example.com'],
      ['payto', 'cashme', r'$ana'],
      ['payto', 'bip352', 'sp1qexample'],
    ],
  );
  print(
    'destinations valid: '
    '${invalidPaymentTargetReason(destinations) == null}',
  );

  // No payto tags: the emptied list, which replaces the
  // previous destinations.
  final emptied = Event.create(
    author,
    kind: 10133,
    content: '',
    createdAt: now + 10,
    tags: [],
  );
  print(
    'emptied list valid: '
    '${invalidPaymentTargetReason(emptied) == null}',
  );

  // The type must be lowercase; an uppercase type is
  // rejected wherever the tag appears.
  final malformed = Event.create(
    author,
    kind: 10133,
    content: '',
    createdAt: now + 20,
    tags: [
      ['payto', 'Bitcoin', 'bc1qexample'],
    ],
  );
  print('uppercase type: ${invalidPaymentTargetReason(malformed)}');
}
