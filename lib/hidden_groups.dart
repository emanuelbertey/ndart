/// Which private/hidden NIP-29 groups must not be served to a
/// given set of authenticated pubkeys, cached per set
/// (see group_cache.dart).
library;

import 'group_rebuild.dart';
import 'session.dart';

/// The groups whose content/metadata must not be served to
/// whoever is authenticated as [authenticated] (private or
/// hidden groups they are not a member of): `messages` holds
/// the private groups (their messages are withheld) and
/// `metadata` the hidden ones (their metadata is withheld).
/// Cached per set of authenticated pubkeys in the store's
/// global group cache (group_cache.dart): the returned sets
/// are shared between requests and must not be mutated.
({Set<String> messages, Set<String> metadata}) hiddenGroups(
    Session session, Set<String> authenticated) {
  final key = (authenticated.toList()..sort()).join('\u0000');
  final cache = session.globalGroupCache.hidden;
  // touching marks it recent (LRU)
  final stored = cache[key];
  if (stored != null) return stored;
  final ids = <String>{
    for (final f in session.store.prepared.selectPrepared(
        'SELECT DISTINCT t.value AS v FROM event_tags t '
        'JOIN events e ON e.id = t.event_id '
        "WHERE e.kind = 9007 AND t.name = 'h'",
        const []))
      f['v'] as String,
    for (final f in session.store.prepared.selectPrepared(
        'SELECT DISTINCT t.value AS v FROM event_tags t '
        'JOIN events e ON e.id = t.event_id '
        "WHERE e.kind = 39000 AND t.name = 'd'",
        const []))
      f['v'] as String,
  };
  final messages = <String>{};
  final metadata = <String>{};
  for (final id in ids) {
    final state = groupState(session, id);
    if (state == null) continue;
    if (authenticated.any(state.members.contains)) continue;
    if (state.isPrivate) messages.add(id);
    if (state.isHidden) metadata.add(id);
  }
  final result = (messages: messages, metadata: metadata);
  cache.save(key, result);
  return result;
}
