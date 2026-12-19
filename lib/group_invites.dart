/// NIP-29 invites (9009/9021): the code is never stored or
/// broadcast in plain text, only its hash in a dedicated table,
/// so reading the group does not give the invite away. A group
/// admin creates an invite with a kind 9009 event carrying the
/// `h` group tag and a `code` tag; the relay keeps just the
/// hash and does not store or relay the event itself. A join
/// request (kind 9021) presenting the same `code` is accepted
/// once, and the invite is then marked as used, so a closed
/// group can be entered with an invite but the code cannot be
/// replayed by someone else.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'session.dart';

/// Creates the invites table if it does not exist yet: one row
/// per (group, hash) pair, with `usado` ("used") at 0 until the
/// code is redeemed by a 9021 join. It is idempotent, so it can
/// be called before every use without checking anything first.
/// The column names are part of the stored schema and stay as
/// they are.
void ensureGroupInvites(Session session) {
  session.store.prepared.executePrepared('''
    CREATE TABLE IF NOT EXISTS nip29_invites (
      grupo TEXT NOT NULL, hash TEXT NOT NULL, usado INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (grupo, hash))''', const []);
}

/// SHA-256 hash (hex) of the invite code bound to the group:
/// the NUL separator between group and code keeps different
/// pairs from producing the same input text, and binding it to
/// the group means the same code in another group hashes
/// differently. This hash is all that gets stored; the plain
/// code never touches disk.
String groupInviteHash(String group, String code) =>
    sha256.convert(utf8.encode('$group\u0000$code')).toString();
