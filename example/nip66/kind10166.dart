// NIP-66, kind 10166: the relay monitor announcement.
//
// A monitor (here the relay announcing itself) publishes
// a replaceable kind 10166 saying how often it checks
// relays (`frequency`, in seconds), which checks it runs
// (`c` tags: open, read, write, nip11) and the timeout it
// allows each one. Clients and other relays read it next
// to the kind 30166 monitoring records.
//
// In ndart this event is one of the relay's own
// self-events, and self-publication is off by default:
// with `auto_push = false` in relay.toml nothing is
// signed and no connection is opened. This example shows
// both states without touching the network: off builds
// no events at all, on builds the signed 10002/30166/
// 10166 set (it does not publish it anywhere).
//
// Run it from the package root:
//
//   dart run example/nip66/kind10166.dart

import 'dart:io';

import 'package:ndart/config_relay.dart';
import 'package:ndart/identidad.dart';
import 'package:ndart/publicacion_relay.dart';

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('ndart_ejemplo_');
  try {
    final identidad = IdentidadRelay.cargarOCrear('${dir.path}/identidad.key');

    // Default: auto_push off, so no self-events and
    // publishing is a no-op that opens no connection.
    final apagada = PublicacionRelay(const ConfigRelay(), identidad);
    print('off, self-events: ${apagada.eventosPropios().length}');
    print('off, accepted OKs: ${await apagada.publicarAhora()}');

    // On, with an own URL: the three self-events are
    // built and signed. Publishing them to the seed
    // relays is iniciar()/publicarAhora()'s job.
    final encendida = PublicacionRelay(
      const ConfigRelay(
        urlPublica: 'wss://relay.example.com',
        autoPush: true,
        relaysPublicacion: ['wss://seed.example.com'],
      ),
      identidad,
    );
    for (final evento in encendida.eventosPropios()) {
      print('kind ${evento.kind}: ${evento.tags}');
    }
  } finally {
    await dir.delete(recursive: true);
  }
}
