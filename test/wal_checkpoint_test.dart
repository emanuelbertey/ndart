/// Deferred WAL checkpointing (wal_checkpoint.dart):
/// the autocheckpoint threshold follows
/// `[database] wal_checkpoint_mb`, and the background
/// isolate copies the WAL back into the database file
/// without the writer paying for it inside COMMIT.
library;

import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

void main() {
  test('autocheckpoint threshold follows wal_checkpoint_mb', () async {
    final dir = await Directory.systemTemp.createTemp('wal_ckpt_cfg');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open(
      '${dir.path}/relay.db',
      const RelayConfig(walCheckpointMb: 8),
    );
    final pages =
        store.db.select('PRAGMA wal_autocheckpoint').first.values.first as int;
    final pageSize =
        store.db.select('PRAGMA page_size').first.values.first as int;
    expect(pages * pageSize, 8 * 1024 * 1024);
    store.close();

    final legacy = SqliteStore.open(
      '${dir.path}/legacy.db',
      const RelayConfig(walCheckpointMb: 0),
    );
    expect(
      legacy.db.select('PRAGMA wal_autocheckpoint').first.values.first,
      1000,
    );
    legacy.close();
  });

  test('background isolate checkpoints the WAL off the writer', () async {
    final dir = await Directory.systemTemp.createTemp('wal_ckpt_bg');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    // 1 MiB threshold: a few hundred fat notes pass it.
    final store = SqliteStore.open(path, const RelayConfig(walCheckpointMb: 1));
    store.startWalCheckpointer();
    final keys = NostrKeys.generate();
    final filler = 'x' * 4000;
    store.saveBatch([
      for (var i = 0; i < 600; i++)
        Event.create(
          keys,
          kind: 1,
          content: '$filler$i',
          createdAt: 1700000000 + i,
        ),
    ]);
    final wal = File('$path-wal');
    // The checkpoint copies pages into the main file; the
    // WAL file itself is only truncated on close, so the
    // observable is the database file growing past the
    // schema-only size while the store is still open.
    final dbFile = File(path);
    var checkpointed = false;
    for (var i = 0; i < 100 && !checkpointed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      checkpointed = dbFile.lengthSync() > 1024 * 1024;
    }
    expect(wal.existsSync(), isTrue);
    expect(checkpointed, isTrue, reason: 'background checkpoint never landed');
    store.close();
    // Clean close leaves no WAL behind.
    expect(wal.existsSync() && wal.lengthSync() > 0, isFalse);
  });
}
