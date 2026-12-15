/// Cadena de validadores de forma, segunda parte: git,
/// contactos, reacciones, reposts, comentarios, reportes,
/// código, etiquetas, insignias, estados, encuestas,
/// ajedrez y DVM. Primer motivo de rechazo o null.
///
/// Second part of the event-shape validator chain: git,
/// contacts, reactions, reposts, comments, reports, code
/// snippets, subject tags, labels, badges, statuses,
/// polls, chess games and data vending machines. It
/// returns the first rejection reason, or null when the
/// event passes every check in this part.
library;

import '../ajedrez.dart';
import '../asunto.dart';
import '../codigo.dart';
import '../comentario.dart';
import '../contactos.dart';
import '../dvm.dart';
import '../encuesta.dart';
import '../estado.dart';
import '../etiqueta.dart';
import '../evento.dart';
import '../git.dart';
import '../insignia.dart';
import '../reaccion.dart';
import '../reporte.dart';
import '../repost.dart';

/// Primer motivo de rechazo de esta parte de la cadena, o
/// null si el evento pasa todos estos validadores.
///
/// First rejection reason from this part of the chain, or
/// null if [evento] passes every validator here.
///
/// The checks run in a fixed order and each one only
/// applies to its own kinds (or to its tag wherever it
/// appears), so an unrelated event passes through
/// untouched. Order matters where kinds or tags overlap:
/// NIP-34 git events (30617/30618, 1617-1619, 1621,
/// 1630-1633, 10317) run first, because their `r` tag is
/// a commit and their `t` tag is a free label, not a
/// NIP-24 hashtag. Then come NIP-02 follow lists (3),
/// NIP-25 reactions (7/17), NIP-18 reposts (6/16) and
/// quote tags, NIP-22 comments (1111), and NIP-56
/// reports (1984). NIP-C0 code snippets (1337) run
/// before NIP-32, because the snippet `l` tag names the
/// programming language, not a label; NIP-14 note
/// subjects and NIP-32 labels (1985) follow. Next are
/// NIP-58 badges (30009/8/10008/30008), NIP-38 statuses
/// (30315), NIP-88 polls (1068/1018) and NIP-64 chess
/// games (64). NIP-90 data vending machines (5000-5999,
/// 6000-6999, 7000) run last in this part, before the
/// NIP-73 check elsewhere in the chain, because the
/// DVM `i` tag is the job input, not an external
/// content identifier. The detailed shape rules live in
/// each NIP's own validator; this function only chains
/// them.
String? motivoSocialInvalido(Evento evento) {
  // NIP-34: git bien formado (repo 30617/estado 30618, patch
  // 1617, PR 1618/update 1619, issue 1621, estados 1630-1633,
  // grasp 10317; r es commit y t etiqueta libre, no NIP-24).
  final motivoGit = motivoGitInvalido(evento);
  if (motivoGit != null) return motivoGit;
  // NIP-02: lista de seguidos kind 3 bien formada (p hex64 sin
  // repetir, relay hint ws/wss, content vacío o JSON de relays).
  final motivoContactos = motivoContactosInvalido(evento);
  if (motivoContactos != null) return motivoContactos;
  // NIP-25: reacción kind 7/17 bien formada (e/k+i, emoji).
  final motivoReaccion = motivoReaccionInvalida(evento);
  if (motivoReaccion != null) return motivoReaccion;
  // NIP-18: repost kind 6/16 bien formado y quote q válido; el
  // JSON embebido tiene que ser el evento del tag e, firmado.
  final motivoRepost = motivoRepostInvalido(evento);
  if (motivoRepost != null) return motivoRepost;
  // NIP-22: comentario kind 1111 bien formado (raíz mayúsculas,
  // padre minúsculas, K/k coherentes, nunca sobre kind 1).
  final motivoComentario = motivoComentarioInvalido(evento);
  if (motivoComentario != null) return motivoComentario;
  // NIP-56: reporte kind 1984 bien formado (p + tipo en e/p/x).
  final motivoReporte = motivoReporteInvalido(evento);
  if (motivoReporte != null) return motivoReporte;
  // NIP-C0: fragmento de código 1337 bien formado (content
  // con código, l lenguaje en minúscula, name/extension/
  // description/runtime únicos, license SPDX y dep
  // repetibles sin repetir, repo URL o coordenada 30617).
  // Va antes de NIP-32: el l del fragmento es el lenguaje,
  // no una etiqueta.
  final motivoCodigo = motivoCodigoInvalido(evento);
  if (motivoCodigo != null) return motivoCodigo;
  // NIP-14: asunto de nota kind 1 bien formado (un solo
  // tag subject, con valor, de una sola línea).
  final motivoAsunto = motivoAsuntoInvalido(evento);
  if (motivoAsunto != null) return motivoAsunto;
  // NIP-32: etiqueta kind 1985 (l + objetivo e/p/a/r/t, marca
  // de namespace L) y auto-reporte L/l en otros kinds.
  final motivoEtiqueta = motivoEtiquetaInvalida(evento);
  if (motivoEtiqueta != null) return motivoEtiqueta;
  // NIP-58: insignias (definición 30009, premio 8 solo del
  // emisor, pares a/e en perfil 10008 y set 30008).
  final motivoInsignia = motivoInsigniaInvalida(evento);
  if (motivoInsignia != null) return motivoInsignia;
  // NIP-38: estado kind 30315 bien formado (d de tipo, a lo
  // sumo un enlace r/p/e/a, emoji custom con forma NIP-30).
  final motivoEstado = motivoEstadoInvalido(evento);
  if (motivoEstado != null) return motivoEstado;
  // NIP-88: encuesta kind 1068 / respuesta kind 1018 bien
  // formada (option/polltype/endsAt; e único + response).
  final motivoEncuesta = motivoEncuestaInvalida(evento);
  if (motivoEncuesta != null) return motivoEncuesta;
  // NIP-64: ajedrez kind 64 con PGN sintácticamente válido
  // en content (el relay MAY rechazar PGN inválido; la
  // legalidad de las jugadas es del cliente).
  final motivoAjedrez = motivoAjedrezInvalido(evento);
  if (motivoAjedrez != null) return motivoAjedrez;
  // NIP-90: trabajo DVM bien formado (pedido 5000-5999 con
  // i/output/param/bid/relays/p, resultado 6000-6999 =
  // pedido+1000 con e/p/request coherentes, feedback 7000
  // con status; cifrado sin filtrar i/param en claro). Va
  // antes de NIP-73, cuyo i es otro: el de DVM es la entrada.
  final motivoDvm = motivoDvmInvalido(evento);
  if (motivoDvm != null) return motivoDvm;
  return null;
}
