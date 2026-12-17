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
/// [explicitPath] (an explicit path, e.g. from the command
/// line) wins as given, without checking that it exists;
/// next is a non-empty `RELAY_CONFIG` entry in [environment]
/// (the process environment), also taken as given. With
/// neither, the candidates are tried in order through
/// [exists] (the file-existence check): `relay.toml` in
/// [currentDirectory] (the working directory), next to the
/// executable at [executablePath], and in that folder's
/// parent. The first existing candidate is returned; when
/// none exists, `./relay.toml` under [currentDirectory] is
/// returned so the relay runs on defaults and knows where
/// the file would go.
String resolveConfigPath({
  String? explicitPath,
  Map<String, String> environment = const {},
  required String currentDirectory,
  required String executablePath,
  required bool Function(String path) exists,
}) {
  if (explicitPath != null) return explicitPath;
  final fromEnvironment = environment['RELAY_CONFIG'];
  if (fromEnvironment != null && fromEnvironment.isNotEmpty) {
    return fromEnvironment;
  }
  String join(String dir, String name) =>
      dir.endsWith('/') || dir.endsWith(r'\') ? '$dir$name' : '$dir/$name';
  String parent(String path) {
    final cut = path.lastIndexOf(RegExp(r'[/\\]'));
    return cut <= 0 ? path : path.substring(0, cut);
  }

  final exeDir = parent(executablePath);
  for (final candidate in [
    join(currentDirectory, 'relay.toml'),
    join(exeDir, 'relay.toml'),
    join(parent(exeDir), 'relay.toml'),
  ]) {
    if (exists(candidate)) return candidate;
  }
  return join(currentDirectory, 'relay.toml');
}
