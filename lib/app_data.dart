/// NIP-78, relay side: arbitrary, private app data.
///
/// Kind 30078 (addressable): the `d` tag names the app and
/// the context; content and the other tags are free-form.
/// Kind 78 (regular): several events of the same type,
/// grouped by a unique tag the app picks (the spec
/// recommends it but does not require it, so a kind 78
/// without a grouping tag is not rejected here).
///
/// What the spec does require of the relay (SHOULD):
/// demand NIP-42 AUTH before accepting or serving
/// 78/30078, and serve them only to the authenticated
/// owner (the same pubkey as the author). That is applied
/// by event_handler (accepting plus live broadcast),
/// req/count/neg_handler (requesting without auth) and
/// the SQL gate in sqlite_store (serving, counting and
/// reconciling only for the owner).
library;

import 'event.dart';

/// The NIP-78 app-data kinds.
const kindsAppData = {78, 30078};

/// Whether [kind] is one of the NIP-78 app-data kinds
/// (78 or 30078).
bool isDataApp(int kind) => kindsAppData.contains(kind);

/// Whether a filter explicitly asks for app data. A filter
/// without kinds does not count: a broad REQ is not
/// rejected, the SQL gate hides the events instead.
bool requestsDataApp(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isDataApp);

/// Null when the event is well formed under NIP-78;
/// otherwise the rejection reason. Only kind 30078 is
/// checked here: it must carry exactly one non-empty `d`
/// tag naming the app/context. Other kinds, including
/// kind 78, always return null.
String? invalidAppDataReason(Event event) {
  if (event.kind != 30078) return null;
  final ds = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'd') t,
  ];
  if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
    return 'invalid: kind 30078 exige un tag d no vacío con la '
        'app/contexto (NIP-78)';
  }
  return null;
}
