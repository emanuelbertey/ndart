/// Portones SQL de privacidad: privados (NIP-04/17/37/78) y
/// grupos NIP-29 privados/ocultos, con tabla temporal de ids
/// ocultos materializada por diferencia.
///
/// SQL privacy gates: private events (NIP-04/17/37/78) and
/// private/hidden NIP-29 groups, with a temporary table of
/// hidden ids materialized by difference.
library;

import 'package:sqlite3/sqlite3.dart';

import 'consulta_sql.dart';

/// WHERE de varias consultas unidas por OR, cada una con su
/// prefiltro FTS adentro del paréntesis (consulta_sql.dart,
/// matchFts): contar o buscar ocultos con `search` también
/// entra por el índice de trigramas y el LIKE verifica exacto
/// solo los candidatos, en vez de escanear la tabla entera.
///
/// WHERE clause joining several queries with OR, each with its
/// FTS prefilter inside the parentheses (consulta_sql.dart,
/// matchFts): counting or searching hidden events with `search`
/// also goes through the trigram index and the LIKE check only
/// verifies the candidates exactly, instead of scanning the
/// whole table. Returns the SQL text and its parameters.
(String, List<Object?>) dondeOConsultas(List<ConsultaSql> consultas) {
  final partes = <String>[];
  final params = <Object?>[];
  for (final c in consultas) {
    if (c.matchFts == null) {
      partes.add('(${c.where})');
      params.addAll(c.params);
    } else {
      partes.add('(${c.where} AND events.rowid IN '
          '(SELECT rowid FROM events_fts WHERE events_fts MATCH ?))');
      params
        ..addAll(c.params)
        ..add(c.matchFts);
    }
  }
  return (partes.join(' OR '), params);
}

/// Builds the SQL privacy-gate conditions over the events
/// table: [portonPrivados] for private kinds and [portonGrupos]
/// for private/hidden NIP-29 groups. Each gate returns a WHERE
/// fragment plus its parameters, ready to AND into a query.
class PortonesSqlite {
  /// Creates the gates over the relay database connection.
  PortonesSqlite(this._db);

  final Database _db;

  /// Condición de privados: todo pasa salvo kind 4 (NIP-04,
  /// solo autor o destinatario del tag `p` autenticados),
  /// kind 1059 (NIP-17, exige estar autenticado como el pubkey
  /// del tag `p`) y
  /// kinds 78/30078 (NIP-78) y 31234/1234/10013 (NIP-37), solo
  /// su dueño autenticado, o sea pubkey del evento entre los
  /// autenticados.
  ///
  /// Private-events condition: everything passes except kind 4
  /// (NIP-04, only the authenticated author or `p`-tag
  /// recipient), kind 1059 (NIP-17, requires being authenticated
  /// as the `p` tag's pubkey) and kinds 78/30078 (NIP-78) and
  /// 31234/1234/10013 (NIP-37), only their authenticated owner,
  /// that is, the event pubkey among the authenticated ones.
  (String, List<Object?>) portonPrivados(Set<String> autenticados) {
    if (autenticados.isEmpty) {
      return ('kind NOT IN (4, 1059, 78, 30078, 31234, 1234, 10013)', const []);
    }
    final marcas = List.filled(autenticados.length, '?').join(', ');
    return (
      "((kind != 1059 OR id IN (SELECT event_id FROM event_tags "
          "WHERE name = 'p' AND value IN ($marcas))) AND "
          "(kind != 4 OR pubkey IN ($marcas) OR id IN "
          "(SELECT event_id FROM event_tags "
          "WHERE name = 'p' AND value IN ($marcas))) AND "
          "(kind NOT IN (78, 30078, 31234, 1234, 10013) "
          "OR pubkey IN ($marcas)))",
      [...autenticados, ...autenticados, ...autenticados, ...autenticados],
    );
  }

  /// Condición NIP-29: mensajes (`h`) de grupos privados y
  /// metadata (`d`, 39000-39005) de grupos ocultos no se sirven
  /// a no-miembros. Los ids a ocultar los calcula grupos_ocultos.dart
  /// según quién está autenticado en la conexión.
  ///
  /// Los ids van a una tabla temporal materializada una vez por
  /// conjunto distinto y el portón es un NOT EXISTS correlacionado
  /// por fila candidata (PK de event_tags + PK de la temporal):
  /// antes era un `IN (?, ?, ...)` con un parámetro por grupo en
  /// cada consulta, y SQLite re-armaba ese índice efímero por REQ
  /// (5.000 grupos privados+ocultos = 10.000 parámetros: REQ
  /// kinds[1] limit=1 48,1 ms y COUNT 27,4 ms de mediana con
  /// banco/bench_grupos.py; con ~16.000 grupos además se pasaba
  /// el límite de variables de SQLite y el REQ moría). La tabla
  /// es TEMP de esta única conexión y todo el acceso es
  /// sincrónico en el isolate principal, sin interleaving.
  /// Los sets se tratan como inmutables (gruposOcultos los cachea
  /// y comparte). Al cambiar de conjunto se aplica solo la
  /// diferencia (entran/salen), no se recarga la tabla entera:
  /// dos usuarios alternando REQ —anónimo que oculta 5.000
  /// grupos y miembro de 1 que oculta 4.999— pagaban borrar y
  /// reinsertar 10.000 filas en cada REQ (medido con
  /// banco/bench_grupos_alternados.py: 0,43 ms solo → 14,0 ms
  /// alternando). Recarga entera solo la primera vez o si
  /// cambia más de la mitad, donde la diferencia no ahorra.
  Set<String>? _tmpMensajes;
  Set<String>? _tmpMetadatos;

  void _materializarOcultos(Set<String> mensajes, Set<String> metadatos) {
    bool mismo(Set<String>? guardado, Set<String> nuevo) =>
        guardado != null &&
        (identical(guardado, nuevo) ||
            (guardado.length == nuevo.length && guardado.containsAll(nuevo)));
    if (mismo(_tmpMensajes, mensajes) && mismo(_tmpMetadatos, metadatos)) {
      return;
    }
    _db.execute('CREATE TEMP TABLE IF NOT EXISTS grupos_ocultos_tmp '
        '(id TEXT NOT NULL, tipo INTEGER NOT NULL, '
        'PRIMARY KEY (id, tipo))');
    void cargar(Iterable<String> ids, int tipo) {
      final lista = ids.toList();
      // Lotes de 400: 800 parámetros por sentencia, lejos del tope.
      for (var i = 0; i < lista.length; i += 400) {
        final lote =
            lista.sublist(i, i + 400 > lista.length ? lista.length : i + 400);
        _db.execute(
            'INSERT OR IGNORE INTO grupos_ocultos_tmp (id, tipo) VALUES '
            '${List.filled(lote.length, '(?, ?)').join(', ')}',
            [
              for (final id in lote) ...[id, tipo]
            ]);
      }
    }

    void borrar(Iterable<String> ids, int tipo) {
      final lista = ids.toList();
      for (var i = 0; i < lista.length; i += 400) {
        final lote =
            lista.sublist(i, i + 400 > lista.length ? lista.length : i + 400);
        _db.execute(
            'DELETE FROM grupos_ocultos_tmp WHERE tipo = ? AND id IN '
            '(${List.filled(lote.length, '?').join(', ')})',
            [tipo, ...lote]);
      }
    }

    final antesMensajes = _tmpMensajes;
    final antesMetadatos = _tmpMetadatos;
    if (antesMensajes == null || antesMetadatos == null) {
      _db.execute('DELETE FROM grupos_ocultos_tmp');
      cargar(mensajes, 0);
      cargar(metadatos, 1);
    } else {
      // Iteración manual juntando solo los que cambian:
      // Set.difference x4 sobre 5.000 ids costaba más que la
      // actualización SQL por diferencia que habilita.
      (List<String>, List<String>) diferencia(
          Set<String> antes, Set<String> nuevo) {
        if (identical(antes, nuevo)) return (const [], const []);
        return (
          [
            for (final id in antes)
              if (!nuevo.contains(id)) id
          ],
          [
            for (final id in nuevo)
              if (!antes.contains(id)) id
          ],
        );
      }

      final (salenMensajes, entranMensajes) =
          diferencia(antesMensajes, mensajes);
      final (salenMetadatos, entranMetadatos) =
          diferencia(antesMetadatos, metadatos);
      final cambios = salenMensajes.length +
          entranMensajes.length +
          salenMetadatos.length +
          entranMetadatos.length;
      final total = antesMensajes.length +
          antesMetadatos.length +
          mensajes.length +
          metadatos.length;
      if (cambios * 2 > total) {
        _db.execute('DELETE FROM grupos_ocultos_tmp');
        cargar(mensajes, 0);
        cargar(metadatos, 1);
      } else {
        borrar(salenMensajes, 0);
        cargar(entranMensajes, 0);
        borrar(salenMetadatos, 1);
        cargar(entranMetadatos, 1);
      }
    }
    _tmpMensajes = mensajes;
    _tmpMetadatos = metadatos;
  }

  /// NIP-29 condition: messages (`h` tag) of private groups
  /// and metadata (`d` tag, kinds 39000-39005) of hidden
  /// groups are not served to non-members. The hidden ids are
  /// computed by grupos_ocultos.dart from who is authenticated
  /// on the connection, and materialized in a temporary table
  /// updated by difference (see the note on the fields above).
  /// Returns `1` (always true) when nothing is hidden.
  (String, List<Object?>) portonGrupos(
      Set<String> mensajes, Set<String> metadatos) {
    if (mensajes.isEmpty && metadatos.isEmpty) return ('1', const []);
    _materializarOcultos(mensajes, metadatos);
    String noExiste(String tag, int tipo) =>
        'NOT EXISTS (SELECT 1 FROM event_tags t '
        'JOIN grupos_ocultos_tmp o ON o.id = t.value AND o.tipo = $tipo '
        "WHERE t.event_id = events.id AND t.name = '$tag')";
    final cond = <String>[
      if (mensajes.isNotEmpty) noExiste('h', 0),
      if (metadatos.isNotEmpty)
        '(kind NOT BETWEEN 39000 AND 39005 OR ${noExiste('d', 1)})',
    ];
    return (cond.join(' AND '), const []);
  }
}
