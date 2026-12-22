/// Addressable replacement by author+kind+d coordinate looking up
/// candidates in event_tags (bench_direccionable.py): no d tag,
/// empty d and several d (first wins) behave the same as
/// when all author+kind events were scanned.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

String hexFrom(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(
  String name,
  int created,
  List<List<String>> tags, {
  int kind = 30023,
}) => Event(
  id: hexFrom('ev-$name'),
  pubkey: hexFrom('autor'),
  createdAt: created,
  kind: kind,
  tags: tags,
  content: name,
  sig: hexFrom('sig-$name') + hexFrom('sig2-$name'),
);

void main() {
  test('addressable: replaces only the same coordinate', () async {
    final dir = await Directory.systemTemp.createTemp('coordinate');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    List<String> ids() => [
      for (final e in store.query([
        Filter({
          'kinds': [30023],
        }),
      ]))
        e.content,
    ]..sort();

    // Different d coexists; same d newer replaces; older
    // does not clobber.
    expect(
      store.save(
        ev('a1', 100, [
          ['d', 'a'],
        ]),
      ),
      isTrue,
    );
    expect(
      store.save(
        ev('b1', 100, [
          ['d', 'b'],
        ]),
      ),
      isTrue,
    );
    expect(
      store.save(
        ev('a2', 200, [
          ['d', 'a'],
        ]),
      ),
      isTrue,
    );
    expect(
      store.save(
        ev('a0', 50, [
          ['d', 'a'],
        ]),
      ),
      isFalse,
    );
    expect(ids(), ['a2', 'b1']);

    // No d tag and empty d share coordinate ''.
    expect(store.save(ev('sin-d', 100, [])), isTrue);
    expect(
      store.save(
        ev('d-vacio', 200, [
          ['d', ''],
        ]),
      ),
      isTrue,
    );
    expect(ids(), ['a2', 'b1', 'd-vacio']);

    // Several d: first wins; the second is not a coordinate.
    expect(
      store.save(
        ev('multi', 100, [
          ['d', 'x'],
          ['d', 'y'],
        ]),
      ),
      isTrue,
    );
    expect(
      store.save(
        ev('solo-y', 200, [
          ['d', 'y'],
        ]),
      ),
      isTrue,
    );
    expect(ids(), ['a2', 'b1', 'd-vacio', 'multi', 'solo-y']);
    expect(
      store.save(
        ev('x2', 300, [
          ['d', 'x'],
        ]),
      ),
      isTrue,
    );
    expect(ids(), ['a2', 'b1', 'd-vacio', 'solo-y', 'x2']);

    // NIP-09 deletion by coordinate: only that one falls, not the rest.
    final deleted = ev('borra-a', 400, [
      ['a', '30023:${hexFrom('autor')}:a'],
    ], kind: 5);
    expect(store.applyDeletion(deleted), isNull);
    expect(ids(), ['b1', 'd-vacio', 'solo-y', 'x2']);
  });
}
