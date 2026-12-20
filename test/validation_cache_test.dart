/// Verified-signature cache in Event.validate: repeating the
/// same embedded event (repost/zap/DVM/community) does not
/// re-verify Schnorr on the main thread, but semantics
/// do not change — the cache is consulted only after validateWithoutSignature,
/// so touched content with the same id+sig falls on the
/// hash and another sig is another verification.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

Event _copy(Event e, {String? content, String? sig}) => Event(
      id: e.id,
      pubkey: e.pubkey,
      createdAt: e.createdAt,
      kind: e.kind,
      tags: e.tags,
      content: content ?? e.content,
      sig: sig ?? e.sig,
    );

void main() {
  final keys = NostrKeys.fromPrivateKey('0' * 63 + '1');
  final note =
      Event.create(keys, kind: 1, content: 'nota embebida', createdAt: 1000);

  test('repeated valid stays valid', () {
    expect(note.validate(), isNull);
    expect(_copy(note).validate(), isNull);
  });

  test('touched content with same id+sig does not use the cache', () {
    expect(note.validate(), isNull); // fills the cache
    final tampered = _copy(note, content: 'otra cosa');
    expect(tampered.validate(), contains('id no coincide'));
  });

  test('touched sig is another verification and does not verify', () {
    expect(note.validate(), isNull);
    final otherSig =
        (note.sig.startsWith('0') ? '1' : '0') + note.sig.substring(1);
    expect(_copy(note, sig: otherSig).validate(),
        contains('firma Schnorr no verifica'));
    // And the original stays valid after the rejection.
    expect(note.validate(), isNull);
  });

  test('repeated invalid signature stays invalid', () {
    final invalid = _copy(note, sig: '0' * 128);
    expect(invalid.validate(), contains('firma Schnorr no verifica'));
    expect(invalid.validate(), contains('firma Schnorr no verifica'));
  });
}
