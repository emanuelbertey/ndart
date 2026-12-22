// NIP-26, kind 1: delegated signing.
//
// A delegator authorizes a delegate key to publish on its
// behalf under conditions (here: kind 1 notes within a
// time window). The delegate signs the note with its own
// key and adds a `delegation` tag carrying the delegator
// pubkey, the conditions and a token the delegator signed
// over them. The relay stores the note under the
// delegate's pubkey; readers attribute it to the delegator
// by checking the tag. A tag whose token does not verify,
// or whose conditions the event breaks, is rejected: it
// would be a false attribution.
//
// This example builds a valid delegated note, one whose
// kind falls outside the conditions, and one with no tag
// at all, and checks all three with the same validation
// the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip26/kind1.dart

import 'package:ndart/keys.dart';
import 'package:ndart/delegation.dart';
import 'package:ndart/event.dart';

void main() {
  final delegator = NostrKeys.generate();
  final delegate = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // Kind 1 only, valid for the next 30 days.
  final conditions =
      'kind=1&created_at>${now - 60}&created_at<${now + 2592000}';
  final tag = delegationTag(delegator, delegate.publicKey, conditions);
  print('delegation tag: [${tag[0]}, ${tag[1]}, ${tag[2]}, ...]');

  // The delegate signs the note; the tag proves the
  // delegator allowed it under those conditions.
  final note = Event.create(
    delegate,
    kind: 1,
    content: 'hello on behalf of the delegator',
    createdAt: now,
    tags: [tag],
  );
  print('delegated note valid: ${invalidDelegationReason(note) == null}');

  // Same tag on a kind the conditions do not allow: the
  // relay rejects it instead of attributing it falsely.
  final outside = Event.create(
    delegate,
    kind: 0,
    content: '{}',
    createdAt: now,
    tags: [tag],
  );
  print('kind outside conditions: ${invalidDelegationReason(outside)}');

  // Without the tag there is nothing to check: the event
  // is just the delegate speaking for itself.
  final plain = Event.create(
    delegate,
    kind: 1,
    content: 'my own note',
    createdAt: now,
    tags: [],
  );
  print('no tag valid: ${invalidDelegationReason(plain) == null}');
}
