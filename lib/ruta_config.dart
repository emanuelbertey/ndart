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
///
/// Where `relay.toml` lives (double-clicking on Windows
/// without moving files). The artifact ships `ndart.exe`
/// under `bin/` and `relay.toml` at the zip root, and the
/// working directory on a double click is unreliable:
/// looking only for `./relay.toml` left the relay without
/// its config.
///
/// Order: explicit path, then `RELAY_CONFIG`, then
/// `./relay.toml`, then `relay.toml` next to the executable,
/// then `relay.toml` in the executable's parent folder (the
/// `bin/` plus zip-root layout). When none exists, the
/// answer is `./relay.toml` (defaults; that is where the
/// binary would write it). Pure function: everything comes
/// in as a parameter.
library;

/// Resolves the `relay.toml` path to load at startup.
///
/// [rutaExplicita] (an explicit path, e.g. from the command
/// line) wins as given, without checking that it exists;
/// next is a non-empty `RELAY_CONFIG` entry in [entorno]
/// (the process environment), also taken as given. With
/// neither, the candidates are tried in order through
/// [existe] (the file-existence check): `relay.toml` in
/// [directorioActual] (the working directory), next to the
/// executable at [rutaEjecutable], and in that folder's
/// parent. The first existing candidate is returned; when
/// none exists, `./relay.toml` under [directorioActual] is
/// returned so the relay runs on defaults and knows where
/// the file would go.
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
      dir.endsWith('/') || dir.endsWith(r'\') ? '$dir$nombre' : '$dir/$nombre';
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
