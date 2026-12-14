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
library;

class CacheLruBytes<K, V> {
  CacheLruBytes({required this.presupuestoBytes, required this.estimarBytes});

  /// Techo de bytes estimados de este cache.
  final int presupuestoBytes;

  /// Bytes estimados de una entrada (clave + valor + overhead).
  final int Function(K clave, V valor) estimarBytes;

  // Orden de inserción = antigüedad (reinsertar al tocar).
  final _entradas = <K, (V, int)>{};
  var _bytes = 0;

  int get length => _entradas.length;
  int get bytes => _bytes;
  bool containsKey(K clave) => _entradas.containsKey(clave);
  Iterable<K> get keys => _entradas.keys;
  Iterable<V> get values => _entradas.values.map((e) => e.$1);

  /// Valor cacheado o null; tocarlo lo deja como reciente.
  V? operator [](K clave) {
    final entrada = _entradas.remove(clave);
    if (entrada == null) return null;
    _entradas[clave] = entrada;
    return entrada.$1;
  }

  /// Inserta y desaloja los más viejos hasta entrar en el
  /// presupuesto. Devuelve los desalojados (para cerrar
  /// recursos, p. ej. sentencias preparadas).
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

  V? remove(K clave) {
    final entrada = _entradas.remove(clave);
    if (entrada == null) return null;
    _bytes -= entrada.$2;
    return entrada.$1;
  }

  void clear() {
    _entradas.clear();
    _bytes = 0;
  }
}
