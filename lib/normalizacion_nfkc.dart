/// Normalización Unicode NFKC propia: dart:core no la trae y
/// NIP-49 la pide para la contraseña (la misma contraseña
/// tecleada en otro cliente tiene que derivar la misma clave).
/// Tablas Unicode 15.0 en nfkc_datos.dart (generadas por
/// banco/generar_nfkc.py, descomprimidas una sola vez al primer
/// uso); Hangul se descompone y compone por algoritmo, como
/// manda el estándar. Verificada contra unicodedata de Python
/// para todos los codepoints (banco/nip49.py trae el ejemplo de
/// la spec; la barrida completa se hizo al implementarla).
library;

import 'dart:convert';
import 'dart:io';

import 'nfkc_datos.dart';

class _Tablas {
  _Tablas(this.descomposicion, this.claseCombinacion, this.composicion);

  /// Codepoint -> descomposición de un nivel (canónica o de
  /// compatibilidad; para NFKC van las dos).
  final Map<int, List<int>> descomposicion;

  /// Codepoint -> clase de combinación canónica (ccc), solo
  /// los que no son 0.
  final Map<int, int> claseCombinacion;

  /// (a << 21 | b) -> compuesto canónico, sin exclusiones.
  final Map<int, int> composicion;
}

_Tablas? _tablas;

List<int> _descomprimir(String b64) => ZLibDecoder().convert(base64Decode(b64));

_Tablas _cargar() {
  final previas = _tablas;
  if (previas != null) return previas;
  final descomposicion = <int, List<int>>{};
  final clase = <int, int>{};
  final datos = _descomprimir(nfkcDescomposicionesB64);
  var i = 0;
  int varint() {
    var valor = 0, corrimiento = 0;
    while (true) {
      final b = datos[i++];
      valor |= (b & 0x7f) << corrimiento;
      if (b & 0x80 == 0) return valor;
      corrimiento += 7;
    }
  }

  var cp = 0;
  while (i < datos.length) {
    cp += varint();
    final largo = datos[i++];
    if (largo > 0) {
      descomposicion[cp] = [for (var k = 0; k < largo; k++) varint()];
    }
    final ccc = datos[i++];
    if (ccc != 0) clase[cp] = ccc;
  }
  final composicion = <int, int>{};
  final datosComp = _descomprimir(nfkcComposicionesB64);
  i = 0;
  int varintComp() {
    var valor = 0, corrimiento = 0;
    while (true) {
      final b = datosComp[i++];
      valor |= (b & 0x7f) << corrimiento;
      if (b & 0x80 == 0) return valor;
      corrimiento += 7;
    }
  }

  var a = 0;
  while (i < datosComp.length) {
    a += varintComp();
    final b = varintComp();
    composicion[(a << 21) | b] = varintComp();
  }
  return _tablas = _Tablas(descomposicion, clase, composicion);
}

// Hangul: constantes del algoritmo de descomposición/composición.
const _sBase = 0xac00, _lBase = 0x1100, _vBase = 0x1161, _tBase = 0x11a7;
const _lCount = 19, _vCount = 21, _tCount = 28;
const _nCount = _vCount * _tCount; // 588
const _sCount = _lCount * _nCount; // 11172

void _descomponer(_Tablas t, int cp, List<int> salida) {
  if (cp >= _sBase && cp < _sBase + _sCount) {
    final indice = cp - _sBase;
    salida.add(_lBase + indice ~/ _nCount);
    salida.add(_vBase + (indice % _nCount) ~/ _tCount);
    final cola = indice % _tCount;
    if (cola != 0) salida.add(_tBase + cola);
    return;
  }
  final partes = t.descomposicion[cp];
  if (partes == null) {
    salida.add(cp);
    return;
  }
  for (final parte in partes) {
    _descomponer(t, parte, salida);
  }
}

int? _componer(_Tablas t, int a, int b) {
  // Hangul L + V y LV + T.
  if (a >= _lBase &&
      a < _lBase + _lCount &&
      b >= _vBase &&
      b < _vBase + _vCount) {
    return _sBase + ((a - _lBase) * _vCount + (b - _vBase)) * _tCount;
  }
  if (a >= _sBase &&
      a < _sBase + _sCount &&
      (a - _sBase) % _tCount == 0 &&
      b > _tBase &&
      b < _tBase + _tCount) {
    return a + (b - _tBase);
  }
  return t.composicion[(a << 21) | b];
}

/// [texto] en forma NFKC: descomposición de compatibilidad,
/// reordenamiento canónico de marcas combinantes y composición
/// canónica. ASCII y lo ya normalizado sale igual.
String normalizarNfkc(String texto) {
  // Camino rápido: ASCII puro ya está en NFKC.
  var ascii = true;
  for (final unidad in texto.codeUnits) {
    if (unidad >= 0x80) {
      ascii = false;
      break;
    }
  }
  if (ascii) return texto;
  final t = _cargar();
  final descompuesto = <int>[];
  for (final cp in texto.runes) {
    _descomponer(t, cp, descompuesto);
  }
  // Reordenamiento canónico: burbuja estable por ccc (las
  // secuencias combinantes son cortas; un starter ccc=0 frena).
  for (var i = 1; i < descompuesto.length; i++) {
    final ccc = t.claseCombinacion[descompuesto[i]] ?? 0;
    if (ccc == 0) continue;
    var j = i;
    while (j > 0) {
      final cccPrev = t.claseCombinacion[descompuesto[j - 1]] ?? 0;
      if (cccPrev <= ccc) break;
      final tmp = descompuesto[j - 1];
      descompuesto[j - 1] = descompuesto[j];
      descompuesto[j] = tmp;
      j--;
    }
  }
  // Composición canónica con la regla de bloqueo: una marca no
  // compone con el starter si en el medio hay otra con ccc
  // mayor o igual (o un starter).
  final salida = <int>[];
  var starter = -1;
  var ultimoCcc = 0;
  for (final cp in descompuesto) {
    final ccc = t.claseCombinacion[cp] ?? 0;
    if (starter >= 0 && (ultimoCcc < ccc || ultimoCcc == 0)) {
      final compuesto = _componer(t, salida[starter], cp);
      if (compuesto != null) {
        salida[starter] = compuesto;
        continue;
      }
    }
    if (ccc == 0) starter = salida.length;
    salida.add(cp);
    ultimoCcc = ccc;
  }
  return String.fromCharCodes(salida);
}
