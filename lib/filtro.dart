/// Filtro REQ NIP-01 + NIP-12: cualquier `#<una letra>` (también
/// mayúscula) filtra por el segundo elemento del tag de esa
/// letra, OR entre valores y AND entre letras. [coincide] es
/// para difusión en vivo de un evento suelto; la consulta
/// guardada va a SQL (consulta_sql.dart) sobre `event_tags`.
///
/// El filtro se parsea una sola vez al construirlo: la difusión lo
/// prueba contra cada evento que entra, y antes cada getter
/// realocaba sus listas/mapa (y `coincide` bajaba el contenido a
/// minúsculas aunque no hubiera `search`). Medido con
/// banco/bench_difusion.dart (50 clientes × 20 suscripciones):
/// ~1,1 ms/evento solo en probar filtros; parseando una vez,
/// ~0,11 ms/evento con las mismas entregas.
///
/// Los valores se indexan en sets al construir: un filtro puede
/// traer 1.000 valores (limites.dart) y una conexión dejar 200
/// filtros vivos, así que escanear la lista por evento hacía que
/// 10 conexiones abusivas cobraran decenas de ms a cada evento
/// honesto en el hilo principal (banco/bench_difusion_abusiva.dart:
/// authors ×1.000 31-60 ms/evento, #p ×1.000 ~6 ms/evento, search
/// sobre 32 KiB 116-144 ms/evento re-bajando a minúsculas por
/// filtro). Con sets y, por evento, el contenido en minúsculas,
/// el resultado por término de búsqueda y los tags por letra
/// cacheados (clave débil), los cuatro escenarios bajan a
/// <0,21 ms/evento y el costo por filtro es O(1) en valores.
///
/// Y se deduplican al construir (orden de primera aparición):
/// la semántica del filtro es de conjunto, pero la traducción a
/// SQL (consulta_sql.dart) cobraba por copia — 1.000 copias del
/// mismo id eran 1.000 rangos OR y 2,3 s de hilo principal por
/// REQ con 20.000 eventos sembrados, contra 0,93 ms con un solo
/// id (banco/bench_filtro_duplicados.py). Deduplicar acá arregla
/// de una el SQL, la difusión y los chequeos de kinds.
///
/// El `search` en vivo tiene su propio índice por evento
/// ([_IndiceBusqueda]): el cache por término cubre el mismo
/// término repetido, pero 200 filtros con términos DISTINTOS
/// (una conexión: 20 subs × 10 filtros) re-escaneaban el
/// contenido entero por término — medido con
/// banco/bench_difusion_search.dart, un evento honesto de
/// 32 KiB pagaba 34 ms de hilo principal por esa sola conexión
/// (10 conexiones: 387 ms; 90 KiB: 95/968 ms), y el atacante
/// paga solo el REQ inicial. Desde el tercer término distinto
/// se arma un bitset de uni/bi/trigramas del contenido y cada
/// término nuevo se descarta en O(largo del término) si algún
/// n-grama no está; si puede estar, confirma `contains`, así
/// que la semántica es exacta (sin falsos negativos: si el
/// término ocurre, todos sus n-gramas ocurren).
///
/// Y entre filtros de un mismo REQ/COUNT también se deduplica
/// ([Filtro.sinRepetidos]): el tope es 10 filtros, pero nada
/// impedía que fueran 10 copias del mismo, y cada copia pagaba
/// su SELECT con su limit (consultas_sqlite.dart), un OR de 10
/// condiciones idénticas en el COUNT exacto y una copia retenida
/// por suscripción para la difusión. Medido con
/// banco/bench_filtros_repetidos.py (20.000 kind 1, usuario
/// Python por WS): COUNT kinds[1] x10 copias 32-49 ms contra
/// 1,4-2,2 ms con uno, y REQ search corto limit=1 x10 copias
/// 4,7-5,8 ms contra 1,7-2,9 ms, devolviendo lo mismo;
/// deduplicando, x10 copias cuesta lo mismo que uno (COUNT
/// 0,4-0,5 ms —misma clave de cache que el filtro solo— y
/// search 1,4-1,6 ms). La
/// comparación es por conjuntos (el orden de los valores no
/// cambia qué matchea) y de a pares: son como mucho 10 filtros
/// y los distintos cortan en el primer campo que difiere.
///
/// Y el mapa crudo no se retiene: parseado el filtro, [Filtro]
/// guarda solo los campos que usa. Antes guardaba también el
/// `raw` entero, así que el relleno de una clave desconocida
/// (NIP-01 manda ignorarla) y las copias duplicadas ya
/// deduplicadas quedaban vivos mientras viviera la suscripción
/// — medido con banco/bench_filtro_crudo.py: 30 conexiones x
/// 20 subs x 10 filtros con 12 KB de clave desconocida (72 MB
/// que no filtran nada) subieron el RSS de 282 a 376 MB
/// (+94 MB); sin retener el crudo, +4 MB: el relleno muere con
/// el mensaje.
///
/// A NIP-01 REQ filter plus NIP-12 generic tag queries: any
/// `#x` key (one letter, upper case allowed) matches against
/// the second element of that letter's tags, OR within one
/// letter and AND across letters. [Filtro.coincide] tests a
/// single event for live broadcast; stored queries go to SQL
/// instead (consulta_sql.dart). The raw map is parsed once at
/// construction and not retained: values are deduplicated and
/// indexed in sets, so matching one event costs O(1) in the
/// number of filter values, and duplicate filters in one
/// REQ/COUNT are dropped by [Filtro.sinRepetidos].
library;

import 'dart:typed_data';

import 'busqueda.dart';
import 'evento.dart';

/// A parsed subscription filter: ids, authors, kinds, a time
/// window, a limit, an optional NIP-50 `search` and NIP-12
/// `#x` tag values. Every field is optional; an absent field
/// matches everything, while a present but empty list matches
/// nothing.
class Filtro {
  /// Parsea [raw] una sola vez y no lo retiene (ver arriba).
  ///
  /// Parses [raw] once and does not retain it (see above).
  /// Unknown keys are ignored, as NIP-01 requires, and
  /// duplicate values are dropped keeping first appearance.
  Filtro(Map<String, dynamic> raw)
      : ids = _lista(raw, 'ids'),
        authors = _lista(raw, 'authors'),
        kinds = (raw['kinds'] as List?)
            ?.map((k) => (k as num).toInt())
            .toSet()
            .toList(),
        since = (raw['since'] as num?)?.toInt(),
        until = (raw['until'] as num?)?.toInt(),
        limit = (raw['limit'] as num?)?.toInt(),
        search = raw['search'] as String?,
        terminos = terminosBusqueda(raw['search'] as String?),
        tagsFiltro = {
          for (final entrada in raw.entries)
            if (entrada.key.startsWith('#') && entrada.key.length == 2)
              entrada.key[1]: _lista(raw, entrada.key) ?? const [],
        } {
    _idsExactos = _exactos(ids);
    _idsPrefijos = _prefijos(ids);
    _autoresExactos = _exactos(authors);
    _autoresPrefijos = _prefijos(authors);
    _kindsSet = kinds?.toSet();
    _tagsSet = {
      for (final entrada in tagsFiltro.entries)
        entrada.key: entrada.value.toSet(),
    };
  }

  /// Accepted event ids (full hex64 or a shorter prefix).
  final List<String>? ids;

  /// Accepted author pubkeys (full hex64 or a shorter prefix).
  final List<String>? authors;

  /// Accepted event kinds.
  final List<int>? kinds;

  /// Oldest accepted `created_at`, inclusive (unix seconds).
  final int? since;

  /// Newest accepted `created_at`, inclusive (unix seconds).
  final int? until;

  /// Maximum number of stored events to return, if any.
  final int? limit;

  /// The raw NIP-50 `search` string, if present.
  final String? search;

  /// Términos NIP-50 ya parseados (vacío si no hay `search` útil).
  ///
  /// The parsed NIP-50 search terms (empty when there is no
  /// usable `search`); every term must occur in the content.
  final List<String> terminos;

  /// Tags `#e`, `#p`, `#x`...: letra -> valores aceptados.
  ///
  /// NIP-12 tag filters: letter to accepted values.
  final Map<String, List<String>> tagsFiltro;

  // Índices para coincide: hex64 exacto va a set O(1); solo los
  // prefijos cortos (< 64) se escanean, y un valor de más de 64
  // nunca puede ser prefijo de un id/pubkey de 64.
  late final Set<String>? _idsExactos;
  late final List<String> _idsPrefijos;
  late final Set<String>? _autoresExactos;
  late final List<String> _autoresPrefijos;
  late final Set<int>? _kindsSet;
  late final Map<String, Set<String>> _tagsSet;

  static List<String>? _lista(Map<String, dynamic> raw, String clave) =>
      (raw[clave] as List?)?.map((e) => e.toString()).toSet().toList();

  static Set<String>? _exactos(List<String>? valores) => valores == null
      ? null
      : {
          for (final v in valores)
            if (v.length == 64) v,
        };

  static List<String> _prefijos(List<String>? valores) => [
        for (final v in valores ?? const <String>[])
          if (v.length < 64) v,
      ];

  /// [filtros] sin copias del mismo filtro (ver arriba): se
  /// queda la primera aparición y el orden de los demás no
  /// cambia. Con 0/1 filtros devuelve la lista tal cual.
  ///
  /// [filtros] with copies of the same filter removed (see
  /// above): the first occurrence stays and the order of the
  /// rest is unchanged. With 0 or 1 filters the list is
  /// returned as is.
  static List<Filtro> sinRepetidos(List<Filtro> filtros) {
    if (filtros.length < 2) return filtros;
    final unicos = <Filtro>[];
    for (final f in filtros) {
      if (!unicos.any(f.mismoQue)) unicos.add(f);
    }
    return unicos;
  }

  /// True when this filter matches exactly the same events
  /// as [otro] and returns the same ones: same ids, authors,
  /// kinds and tags as sets, same since/until/limit and same
  /// search terms (the raw `search` may differ in case or
  /// spacing without changing the meaning).
  ///
  /// true si este filtro matchea exactamente lo mismo que
  /// [otro] y devuelve lo mismo: mismos ids/authors/kinds/tags
  /// como conjuntos, mismos since/until/limit y mismos términos
  /// de búsqueda (el `search` crudo puede diferir en mayúsculas
  /// o espacios sin cambiar la semántica, ver busqueda.dart).
  bool mismoQue(Filtro otro) {
    if (since != otro.since ||
        until != otro.until ||
        limit != otro.limit ||
        !_mismosValores(ids, otro.ids) ||
        !_mismosValores(authors, otro.authors) ||
        !_mismoConjunto(_kindsSet, otro._kindsSet) ||
        !_mismosValores(terminos, otro.terminos) ||
        _tagsSet.length != otro._tagsSet.length) {
      return false;
    }
    for (final entrada in _tagsSet.entries) {
      if (!_mismoConjunto(entrada.value, otro._tagsSet[entrada.key])) {
        return false;
      }
    }
    return true;
  }

  // Las listas ya vienen deduplicadas del constructor: mismo
  // largo y contención en un sentido alcanza para conjuntos.
  static bool _mismosValores(List<String>? a, List<String>? b) =>
      a == null || b == null
          ? a == b
          : a.length == b.length && a.toSet().containsAll(b);

  static bool _mismoConjunto<T>(Set<T>? a, Set<T>? b) => a == null || b == null
      ? a == b
      : a.length == b.length && a.containsAll(b);

  static bool _coincideHex(
          Set<String>? exactos, List<String> prefijos, String valor) =>
      (exactos?.contains(valor) ?? false) ||
      prefijos.any((prefijo) => valor.startsWith(prefijo));

  // Cache por evento (clave débil: muere con el evento): el
  // índice de búsqueda y los tags por letra se arman una vez
  // y los reusan todos los filtros que prueban ese evento, en vez
  // de re-bajar/re-escanear por cada suscripción.
  static final _busqueda = Expando<_IndiceBusqueda>('busqueda');
  static final _tagsPorLetra =
      Expando<Map<String, Set<String>>>('tagsPorLetra');

  /// Whether event [e] matches this filter: every present
  /// field must match (ids/authors by exact hex64 or prefix,
  /// kinds, the since/until window, every search term in the
  /// content, and at least one accepted value per `#x` tag
  /// letter). `limit` does not take part; it only caps how
  /// many stored events a query returns.
  bool coincide(Evento e) {
    if (ids != null && !_coincideHex(_idsExactos, _idsPrefijos, e.id)) {
      return false;
    }
    if (authors != null &&
        !_coincideHex(_autoresExactos, _autoresPrefijos, e.pubkey)) {
      return false;
    }
    if (_kindsSet != null && !_kindsSet!.contains(e.kind)) return false;
    if (since != null && e.createdAt < since!) return false;
    if (until != null && e.createdAt > until!) return false;
    if (terminos.isNotEmpty) {
      final indice = _busqueda[e] ??= _IndiceBusqueda(e.content);
      for (final termino in terminos) {
        if (!indice.contiene(termino)) return false;
      }
    }
    if (_tagsSet.isNotEmpty) {
      var delEvento = _tagsPorLetra[e];
      if (delEvento == null) {
        delEvento = {};
        for (final t in e.tags) {
          if (t.length >= 2) delEvento.putIfAbsent(t[0], () => {}).add(t[1]);
        }
        _tagsPorLetra[e] = delEvento;
      }
      for (final tag in _tagsSet.entries) {
        final valores = delEvento[tag.key];
        // Intersección recorriendo el set más chico: el evento
        // puede traer 2.000 tags de la misma letra.
        final hay = valores != null &&
            (valores.length <= tag.value.length
                ? valores.any(tag.value.contains)
                : tag.value.any(valores.contains));
        if (!hay) return false;
      }
    }
    return true;
  }
}

/// Índice de búsqueda por evento para la difusión en vivo: el
/// contenido en minúsculas, el resultado cacheado por término y,
/// desde el tercer término distinto, un bitset de 2^18 bits con
/// los uni/bi/trigramas del contenido. Armarlo cuesta menos que
/// dos escaneos `contains` de un contenido grande
/// (banco/bench_indice_trigramas.dart: 32 KiB, bitset ~0,31 ms
/// contra ~0,20 ms por escaneo ausente), así que con 1-2
/// términos —el caso honesto— no se arma y se escanea directo;
/// con cientos de términos distintos cada uno se descarta
/// mirando sus n-gramas en el bitset. Es solo prefiltro: un
/// término que puede estar se confirma con `contains`, y uno
/// que está seguro tiene todos sus n-gramas en el bitset (sin
/// falsos negativos, la semántica no cambia). Las colisiones
/// del hash solo fuerzan el escaneo de confirmación. El bitset
/// (32 KiB) vive atado al evento por Expando y muere con él.
class _IndiceBusqueda {
  _IndiceBusqueda(String contenido) : _bajo = contenido.toLowerCase();

  final String _bajo;
  final _vistos = <String, bool>{};
  Uint8List? _bits;
  var _escaneos = 0;

  bool contiene(String termino) {
    final visto = _vistos[termino];
    if (visto != null) return visto;
    if (_bits == null && _escaneos >= 2) _construir();
    final bool esta;
    if (_bits != null && !_puedeContener(termino)) {
      esta = false;
    } else {
      _escaneos++;
      esta = _bajo.contains(termino);
    }
    _vistos[termino] = esta;
    return esta;
  }

  // Hash con dominio por tamaño de n-grama: un unigrama, un
  // bigrama y un trigrama que comparten code units no comparten
  // bit salvo colisión.
  static int _hash1(int a) => (a * 0x9E3779B1 ^ 0x11) & 0x3FFFF;
  static int _hash2(int a, int b) =>
      (a * 0x9E3779B1 ^ b * 0x85EBCA6B ^ 0x22) & 0x3FFFF;
  static int _hash3(int a, int b, int c) {
    var h = a * 0x9E3779B1 ^ b * 0x85EBCA6B ^ c * 0xC2B2AE35;
    h ^= h >> 13;
    return h & 0x3FFFF;
  }

  void _construir() {
    final bits = Uint8List(1 << 15);
    void poner(int h) => bits[h >> 3] |= 1 << (h & 7);
    final n = _bajo.length;
    for (var i = 0; i < n; i++) {
      final a = _bajo.codeUnitAt(i);
      poner(_hash1(a));
      if (i + 1 < n) {
        final b = _bajo.codeUnitAt(i + 1);
        poner(_hash2(a, b));
        if (i + 2 < n) poner(_hash3(a, b, _bajo.codeUnitAt(i + 2)));
      }
    }
    _bits = bits;
  }

  bool _tiene(int h) => _bits![h >> 3] & (1 << (h & 7)) != 0;

  /// Condición necesaria para que [termino] ocurra: todos sus
  /// n-gramas (del tamaño que le toca: 1, 2 o 3) están en el
  /// contenido. Si falta uno, el término seguro no está.
  bool _puedeContener(String termino) {
    final n = termino.length;
    if (n == 1) return _tiene(_hash1(termino.codeUnitAt(0)));
    if (n == 2) {
      return _tiene(_hash2(termino.codeUnitAt(0), termino.codeUnitAt(1)));
    }
    for (var i = 0; i + 2 < n; i++) {
      if (!_tiene(_hash3(termino.codeUnitAt(i), termino.codeUnitAt(i + 1),
          termino.codeUnitAt(i + 2)))) {
        return false;
      }
    }
    return true;
  }
}
