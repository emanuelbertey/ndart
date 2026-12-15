/// Handler del mensaje EVENT: valida, guarda y difunde.
///
/// La cadena de validadores de forma vive en
/// validadores_contenido/sociales/multimedia/listas.dart (en
/// ese orden, con el módulo de grupos NIP-29 en el medio,
/// como siempre), los portones de entrada en
/// portones_evento.dart y la difusión en vivo en
/// difusion_evento.dart. Acá queda el flujo: parseo, firma
/// (pool de isolates), portones, cadena, kinds especiales
/// (5/62/43), guardar y difundir.
library;

import 'dart:convert';
import '../conexion_ws.dart';

import '../acceso.dart';
import '../evento.dart';
import '../expiracion.dart';
import '../cache_grupos.dart';
import '../moderacion_grupo.dart';
import '../validacion_grupo.dart';
import '../hex.dart';
import '../limites.dart';
import '../pool_verificacion.dart';
import '../sesion.dart';
import '../vanish.dart';
import '../verificar.dart';
import 'difusion_evento.dart';
import 'portones_evento.dart';
import 'validadores_contenido.dart';
import 'validadores_listas.dart';
import 'validadores_multimedia.dart';
import 'validadores_sociales.dart';

void alEvento(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  final evento = mensaje.length >= 2 ? Evento.desdeJson(mensaje[1]) : null;
  if (evento == null) {
    // NIP-01: OK MUST en respuesta a EVENT; si trae id se
    // responde OK false, si no hay id no queda otra que NOTICE.
    final crudo = mensaje.length >= 2 ? mensaje[1] : null;
    final id = crudo is Map ? crudo['id'] : null;
    if (id is String) {
      sesion.enviar(
          ws, ['OK', ecoAcotado(id), false, 'invalid: evento mal formado']);
    } else {
      sesion.enviar(ws, ['NOTICE', 'error: evento mal formado']);
    }
    return;
  }
  // Tope de tags antes de verificar la firma (trabajo caro).
  if (evento.tags.length > sesion.config.maxTags) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'invalid: ${evento.tags.length} tags, máximo ${sesion.config.maxTags}'
    ]);
    return;
  }
  // Tope de futuro antes de hashear/verificar (ver limites.dart,
  // maxAdelantoCreatedAtSegundos): un created_at del año 9999
  // fijaba el evento arriba de todo REQ y envenenaba el
  // reemplazable de su autor.
  if (evento.createdAt >
      DateTime.now().millisecondsSinceEpoch ~/ 1000 +
          maxAdelantoCreatedAtSegundos) {
    sesion.enviar(ws, [
      'OK',
      ecoAcotado(evento.id),
      false,
      'invalid: created_at demasiado en el futuro '
          '(máximo $maxAdelantoCreatedAtSegundos s de adelanto)'
    ]);
    return;
  }
  // Duplicado exacto ya guardado (campo a campo contra la
  // fila, AlmacenSqlite.esDuplicadoExacto): ya pasó hash,
  // firma y validadores de forma cuando entró, así que se
  // saltean los tres — re-verificar Schnorr saturaba el pool
  // (banco/bench_duplicado.py) y re-hashear + re-validar la
  // forma en el hilo principal costaba ~3,3 ms por duplicado
  // grande, con el OK honesto a 15-19 s en plena inundación
  // (banco/bench_duplicado_cadena.py). Entra igual a la cadena
  // en orden de llegada y _procesar aplica las reglas de
  // estado/tiempo (bans, expiración, protegido, borrado,
  // grupos) como con cualquier otro. Un id guardado con algún
  // campo distinto no usa el atajo: sigue abajo, donde el
  // hash no cierra.
  if (sesion.almacen.esDuplicadoExacto(evento)) {
    if (sesion.poolVerificacion.trabajadores == 0) {
      _procesar(sesion, ws, evento, duplicadoExacto: true);
    } else if (!sesion.encadenarEvento(
        () async => _procesar(sesion, ws, evento, duplicadoExacto: true),
        esDuplicado: true)) {
      // Cadena llena (ver limites.dart, maxCadenaEventos): el
      // duplicado ya está guardado, reintentar después
      // responde `duplicate`; encolarlo sin tope dejaba que la
      // inundación de duplicados acumulara trabajo y memoria.
      sesion.enviar(ws, [
        'OK',
        evento.id,
        false,
        'rate-limited: cadena de eventos llena, reintentá'
      ]);
    }
    return;
  }
  // Formato e id en este hilo; la firma Schnorr, que es lo
  // caro, va al pool de isolates. El rate limit por conexión
  // ya se aplicó antes de parsear (relay.dart), así que
  // inundar no llena la cola de verificación gratis.
  final motivo = evento.validarSinFirma();
  if (motivo != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivo]);
    return;
  }
  if (sesion.poolVerificacion.trabajadores == 0) {
    // Pool desactivado: verificación sincrónica, como antes.
    if (!verificarFirma(evento.pubkey, hexABytes(evento.id), evento.sig)) {
      sesion.enviar(
          ws, ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
      return;
    }
    _procesar(sesion, ws, evento);
    return;
  }
  final firma =
      sesion.poolVerificacion.verificar(evento.pubkey, evento.id, evento.sig);
  if (firma == null) {
    // Backpressure: cola de verificación llena, se rechaza sin
    // verificar ni guardar (ver limites.dart).
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'rate-limited: cola de verificación llena, reintentá'
    ]);
    return;
  }
  // La firma se verifica ya, en paralelo; el resto (guardar,
  // difundir, OK) corre en orden de llegada por la cadena de
  // la sesión, para no cambiar la semántica de duplicados,
  // reemplazables ni borrados.
  final entro = sesion.encadenarEvento(() async {
    if (await firma == ResultadoFirma.invalida) {
      sesion.enviar(
          ws, ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
      return;
    }
    _procesar(sesion, ws, evento);
  });
  if (!entro) {
    // Solo si la cola de verificación configurada supera el
    // tope de la cadena (ver limites.dart): mismo backpressure
    // que la cola del pool, sin guardar.
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'rate-limited: cadena de eventos llena, reintentá'
    ]);
  }
}

/// Evento ya verificado: reglas por NIP, guardar y difundir.

/// Evento ya verificado: reglas por NIP, guardar y difundir.
/// Corre en el hilo principal y en orden de llegada. Con
/// [duplicadoExacto] se saltean los validadores de forma
/// (funciones puras del evento, ya pasadas al guardarse); los
/// portones de estado/tiempo y el módulo de grupos corren
/// igual.
void _procesar(Sesion sesion, ConexionWs ws, Evento evento,
    {bool duplicadoExacto = false}) {
  if (!pasaPortonesEvento(sesion, ws, evento)) return;
  final g = sesion.gestion;
  if (!duplicadoExacto) {
    final motivoCadena = motivoContenidoInvalido(evento);
    if (motivoCadena != null) {
      sesion.enviar(ws, ['OK', evento.id, false, motivoCadena]);
      return;
    }
  }
  // NIP-29: moderación/join/leave los consume el módulo de
  // grupos; evento normal con h de grupo gestionado se valida
  // (miembro si restringido, supported_kinds, previous, tardío)
  // y metadata 39000-39005 solo la firma el relay.
  if (manejarEventoGrupo(sesion, ws, evento)) return;
  final motivoGrupo = motivoEventoGrupo(sesion, evento);
  if (motivoGrupo != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivoGrupo]);
    return;
  }
  if (!duplicadoExacto) {
    final motivoResto = motivoSocialInvalido(evento) ??
        motivoMultimediaInvalido(evento) ??
        motivoListasInvalido(evento);
    if (motivoResto != null) {
      sesion.enviar(ws, ['OK', evento.id, false, motivoResto]);
      return;
    }
  }
  // NIP-40: expirado (o tag mal formado) no entra ni se difunde.
  final expiracion = Expiracion.desdeEvento(evento);
  if (expiracion.error != null) {
    sesion.enviar(ws, ['OK', evento.id, false, expiracion.error]);
    return;
  }
  if (expiracion.expirado) {
    sesion.enviar(
        ws, ['OK', evento.id, false, 'invalid: evento expirado (NIP-40)']);
    return;
  }
  // NIP-09: lo borrado por su autor no vuelve a entrar.
  if (sesion.almacen.estaBorrado(evento)) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'blocked: evento borrado por su autor (NIP-09)'
    ]);
    return;
  }
  // NIP-09: kind 5 borra lo referenciado antes de guardarse y
  // difundirse, así los suscriptos se enteran del borrado.
  if (evento.kind == 5) {
    invalidarCacheGrupo(sesion);
    final motivoBorrado = sesion.almacen.aplicarBorrado(evento);
    if (motivoBorrado != null) {
      sesion.enviar(ws, ['OK', evento.id, false, motivoBorrado]);
      return;
    }
  }
  // NIP-62: vanish que aplica acá borra todo y deja tumba; el
  // pedido se guarda solo en la tabla vanish, no como evento.
  if (evento.kind == 62) {
    if (relaysVanish(evento).isEmpty) {
      sesion.enviar(ws,
          ['OK', evento.id, false, 'invalid: vanish sin tag relay (NIP-62)']);
      return;
    }
    if (vanishAplica(evento, sesion.urlPublica)) {
      invalidarCacheGrupo(sesion);
      sesion.almacen.aplicarVanish(evento.pubkey, evento.createdAt);
      g.registrarVanish(
          evento.pubkey, evento.createdAt, jsonEncode(evento.aJson()));
      sesion.enviar(ws, ['OK', evento.id, true, '']);
      difundirEvento(sesion, evento);
      return;
    }
  }
  // NIP-43: join/leave efímeros con tag - (ya exigió auth NIP-70).
  if (evento.kind == 28934 || evento.kind == 28936) {
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if ((ahora - evento.createdAt).abs() > 600) {
      sesion.enviar(ws, [
        'OK',
        evento.id,
        false,
        'invalid: created_at fuera de ventana (NIP-43)'
      ]);
      return;
    }
    if (evento.kind == 28936) {
      final era = g.esMiembro(evento.pubkey);
      g.quitarMiembro(evento.pubkey);
      if (era) publicarBaja(sesion, evento.pubkey);
      sesion.enviar(ws, ['OK', evento.id, true, 'info: acceso revocado']);
      return;
    }
    if (g.esMiembro(evento.pubkey)) {
      sesion.enviar(ws, ['OK', evento.id, true, 'duplicate: ya sos miembro']);
      return;
    }
    final claim = evento.tags
        .where((t) => t.length >= 2 && t[0] == 'claim')
        .map((t) => t[1])
        .firstOrNull;
    if (claim == null || !g.claimValido(claim)) {
      sesion.enviar(
          ws, ['OK', evento.id, false, 'restricted: invite code inválido']);
      return;
    }
    g.borrarClaim(claim);
    g.agregarMiembro(evento.pubkey);
    publicarAlta(sesion, evento.pubkey);
    sesion.enviar(ws, ['OK', evento.id, true, 'info: bienvenido']);
    return;
  }
  // Efímero (20000-29999): se difunde pero no se guarda.
  final nuevo = evento.esEfimero || sesion.almacen.guardar(evento);
  if (nuevo && evento.kind >= 39000 && evento.kind <= 39005) {
    invalidarCacheGrupo(sesion, evento.identificadorD);
  }
  sesion
      .enviar(ws, ['OK', evento.id, true, nuevo ? '' : 'duplicate: ya estaba']);
  if (!nuevo) return;
  difundirEvento(sesion, evento);
}
