// Exact duplicate: compared field by field against the stored
// row and hash, signature and shape validators are skipped
// (already passed on entry). A stored id with some field
// tampered does not use the shortcut: the hash does not close and it is rejected
// invalid, without clobbering what is stored.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('isExactDuplicate only with all fields equal', () async {
    final dir = await Directory.systemTemp.createTemp('relay_dup_exacto');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final keys = NostrKeys.generate();
    final note = Event.create(
      keys,
      kind: 1,
      content: 'hola',
      tags: [
        ['t', 'tema'],
        ['p', 'ab' * 32],
      ],
    );
    expect(store.isExactDuplicate(note), isFalse);
    store.save(note);
    expect(store.isExactDuplicate(note), isTrue);
    Event variant({
      String? content,
      List<List<String>>? tags,
      String? sig,
      int? kind,
    }) => Event(
      id: note.id,
      pubkey: note.pubkey,
      createdAt: note.createdAt,
      kind: kind ?? note.kind,
      tags: tags ?? note.tags,
      content: content ?? note.content,
      sig: sig ?? note.sig,
    );
    expect(store.isExactDuplicate(variant(content: 'otro')), isFalse);
    expect(
      store.isExactDuplicate(
        variant(
          tags: [
            ['t', 'otro'],
          ],
        ),
      ),
      isFalse,
    );
    expect(store.isExactDuplicate(variant(sig: '00' * 64)), isFalse);
    expect(store.isExactDuplicate(variant(kind: 2)), isFalse);
    store.close();
    await dir.delete(recursive: true);
  });

  test('over WS: exact duplicate, tampered invalid', () async {
    final r = await start();
    addTearDown(r.close);
    final c = await r.connect();
    final keys = NostrKeys.generate();
    final note = Event.create(keys, kind: 1, content: 'hola duplicado');
    expect((await publish(c, note))[2], isTrue);
    final dup = await publish(c, note);
    expect(dup[2], isTrue);
    expect(dup[3], startsWith('duplicate:'));
    // Same id and signature, tampered content: it is not the stored
    // event and the hash does not close.
    final tampered = note.toJson()..['content'] = 'contenido falso';
    c.send(['EVENT', tampered]);
    var m = await c.next();
    if (m[0] == 'AUTH') m = await c.next();
    expect(m[0], 'OK');
    expect(m[2], isFalse);
    expect(m[3], startsWith('invalid:'));
    // What is stored is still the original.
    final request = await reqUntilEose(c, 's1', {
      'ids': [note.id],
    });
    expect(request.events.single['content'], 'hola duplicado');
  });
}
