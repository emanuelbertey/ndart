// NIP-29, kind 9007: creating a relay-based group.
//
// A kind 9007 (`create-group`) event with an `h` tag naming
// the group creates it: whoever signs it becomes member and
// admin, and the relay later republishes the group metadata
// as kinds 39000-39003. Extra tags such as `private` and
// `hidden` set the group flags.
//
// Behind that, the relay keeps one bounded group cache per
// store, shared by every session: rebuilt group states by id
// and hidden-group sets by authenticated set, both with LRU
// eviction by estimated bytes. Any group, membership or flag
// change invalidates the affected entry (and the hidden
// sets), and the state is rebuilt from the stored events.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9007.dart

import 'package:ndart/cache_grupos.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/config_relay.dart';
import 'package:ndart/evento.dart';

void main() {
  final claves = ClavesNostr.generar();
  final crear = Evento.crear(
    claves,
    kind: 9007,
    content: '',
    tags: const [
      ['h', 'club'],
      ['private'],
      ['hidden'],
    ],
  );
  print('create-group kind: ${crear.kind}, tags: ${crear.tags}');

  // One cache per store; here it is built directly from the
  // relay configuration, whose groups budget is split three
  // quarters for states and one quarter for hidden sets.
  final cache = CacheGrupos(const ConfigRelay(cacheGruposMb: 1));

  // A null state means "not a managed group" and is cached
  // too, so repeated lookups of unknown ids stay cheap.
  cache.estados.guardar('club', null);
  print('cached states: ${cache.estados.length}, '
      'estimated bytes: ${cache.estados.bytes}');
  print('club is managed: ${cache.estados['club'] != null}');

  // A membership or flag change invalidates the group and
  // always clears the hidden sets.
  cache.invalidar('club');
  print('cached states after invalidating: ${cache.estados.length}');
}
