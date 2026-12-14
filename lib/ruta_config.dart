/// Dónde está relay.toml (Emanuel 2026-12-14: doble clic en
/// Windows sin mover archivos). El artifact trae ndart.exe en
/// bin/ y relay.toml en la raíz del zip, y el cwd al hacer
/// doble clic no es confiable: buscar solo ./relay.toml dejaba
/// el relay sin config.
///
/// Orden: ruta explícita > RELAY_CONFIG > ./relay.toml >
/// relay.toml junto al ejecutable > relay.toml en la carpeta
/// padre del ejecutable (layout bin/ + raíz del zip). Si no
/// existe ninguno, ./relay.toml (defaults; ahí guardaría el
/// binario). Función pura: todo entra por parámetro.
library;

String resolverRutaConfig({
  String? rutaExplicita,
  Map<String, String> entorno = const {},
  required String directorioActual,
  required String rutaEjecutable,
  required bool Function(String ruta) existe,
}) {
  if (rutaExplicita != null) return rutaExplicita;
  final deEntorno = entorno['RELAY_CONFIG'];
  if (deEntorno != null && deEntorno.isNotEmpty) return deEntorno;
  String unir(String dir, String nombre) =>
      dir.endsWith('/') || dir.endsWith(r'\')
          ? '$dir$nombre'
          : '$dir/$nombre';
  String padre(String ruta) {
    final corte = ruta.lastIndexOf(RegExp(r'[/\\]'));
    return corte <= 0 ? ruta : ruta.substring(0, corte);
  }

  final dirExe = padre(rutaEjecutable);
  for (final candidato in [
    unir(directorioActual, 'relay.toml'),
    unir(dirExe, 'relay.toml'),
    unir(padre(dirExe), 'relay.toml'),
  ]) {
    if (existe(candidato)) return candidato;
  }
  return unir(directorioActual, 'relay.toml');
}
