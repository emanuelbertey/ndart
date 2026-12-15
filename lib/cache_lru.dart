/// Cache LRU acotada por BYTES estimados contra un presupuesto
/// en MB propio de cada cache (config_relay.dart): al insertar,
/// se desaloja el más viejo hasta entrar en el presupuesto.
/// Emanuel (2026-12-14): "cada uno con su mb y se limpia el mas
/// viejo se va de la cache, uno por tipo".
///
/// El tamaño por entrada lo estima quien usa el cache (clave +
/// valor aproximados + overhead de objeto); no es una medición
/// exacta de heap, es un techo razonable y predecible: llenar
/// un cache no desaloja de otro porque cada uno tiene su
/// presupuesto. Una entrada sola más grande que el presupuesto
/// entero no se guarda (desalojaría todo y seguiría sin entrar).
///
/// LRU cache bounded by estimated BYTES against a per-cache MB
/// budget (see config_relay.dart): on insert, the oldest entries
/// are evicted until the cache fits its budget. Each cache has
/// its own budget, so filling one never evicts from another.
/// The caller estimates each entry's size (key + value + object
/// overhead); it is a reasonable, predictable ceiling, not an
/// exact heap measurement. A single entry larger than the whole
/// budget is not stored.
library;

/// A least-recently-used cache bounded by estimated bytes.
///
/// Reading a key marks it as most recent; inserting evicts the
/// oldest entries until the estimated total fits the budget.
class CacheLruBytes<K, V> {
  /// Creates a cache with a byte [presupuestoBytes] budget and an
  /// [estimarBytes] size estimator for each entry.
  CacheLruBytes({required this.presupuestoBytes, required this.estimarBytes});

  /// Techo de bytes estimados de este cache.
  ///
  /// Ceiling of estimated bytes for this cache.
  final int presupuestoBytes;

  /// Bytes estimados de una entrada (clave + valor + overhead).
  ///
  /// Estimated bytes of one entry (key + value + overhead).
  final int Function(K clave, V valor) estimarBytes;

  // Orden de inserción = antigüedad (reinsertar al tocar).
  final _entradas = <K, (V, int)>{};
  var _bytes = 0;

  /// Number of entries currently cached.
  int get length => _entradas.length;

  /// Total estimated bytes currently cached.
  int get bytes => _bytes;

  /// Whether [clave] is currently cached (does not refresh it).
  bool containsKey(K clave) => _entradas.containsKey(clave);

  /// Cached keys, oldest first.
  Iterable<K> get keys => _entradas.keys;

  /// Cached values, oldest first.
  Iterable<V> get values => _entradas.values.map((e) => e.$1);

  /// Valor cacheado o null; tocarlo lo deja como reciente.
  ///
  /// Cached value for [clave], or null; reading it marks it as
  /// most recently used.
  V? operator [](K clave) {
    final entrada = _entradas.remove(clave);
    if (entrada == null) return null;
    _entradas[clave] = entrada;
    return entrada.$1;
  }

  /// Inserta y desaloja los más viejos hasta entrar en el
  /// presupuesto. Devuelve los desalojados (para cerrar
  /// recursos, p. ej. sentencias preparadas).
  ///
  /// Inserts [valor] under [clave], evicting the oldest entries
  /// until the cache fits its budget. Returns the evicted
  /// entries so the caller can release their resources (for
  /// example, prepared statements). An entry larger than the
  /// whole budget is not stored.
  List<(K, V)> guardar(K clave, V valor) {
    final desalojados = <(K, V)>[];
    final previa = _entradas.remove(clave);
    if (previa != null) _bytes -= previa.$2;
    final costo = estimarBytes(clave, valor);
    if (costo > presupuestoBytes) {
      if (previa != null) desalojados.add((clave, previa.$1));
      return desalojados;
    }
    _entradas[clave] = (valor, costo);
    _bytes += costo;
    while (_bytes > presupuestoBytes && _entradas.length > 1) {
      final vieja = _entradas.keys.first;
      final entrada = _entradas.remove(vieja)!;
      _bytes -= entrada.$2;
      desalojados.add((vieja, entrada.$1));
    }
    return desalojados;
  }

  /// Removes [clave] and returns its value, or null if absent.
  V? remove(K clave) {
    final entrada = _entradas.remove(clave);
    if (entrada == null) return null;
    _bytes -= entrada.$2;
    return entrada.$1;
  }

  /// Drops every entry and resets the byte count to zero.
  void clear() {
    _entradas.clear();
    _bytes = 0;
  }
}
