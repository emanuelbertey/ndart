/// Resolución de relay.toml (doble clic Windows sin mover
/// archivos): RELAY_CONFIG manda; si no, ./relay.toml; si no,
/// junto al ejecutable; si no, en su carpeta padre (layout
/// bin/ndart.exe + relay.toml en la raíz del zip).
import 'dart:io';

import 'package:ndart/config_path.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late String cwd;
  late String exe;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('config_path');
    cwd = '${dir.path}/cwd';
    exe = '${dir.path}/zip/bin/ndart.exe';
    await Directory(cwd).create(recursive: true);
    await Directory('${dir.path}/zip/bin').create(recursive: true);
  });
  tearDown(() => dir.delete(recursive: true));

  String resolve(
          {String? explicit, Map<String, String> environment = const {}}) =>
      resolveConfigPath(
        explicitPath: explicit,
        environment: environment,
        currentDirectory: cwd,
        executablePath: exe,
        exists: (r) => File(r).existsSync(),
      );

  test('RELAY_CONFIG manda sobre todo, exista o no', () async {
    await File('$cwd/relay.toml').writeAsString('');
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(environment: {'RELAY_CONFIG': '/otra/ruta.toml'}),
        '/otra/ruta.toml');
    expect(
        resolve(
            explicit: '/explicita.toml',
            environment: {'RELAY_CONFIG': '/otra/ruta.toml'}),
        '/explicita.toml');
  });

  test('./relay.toml gana sobre el del zip', () async {
    await File('$cwd/relay.toml').writeAsString('');
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(), '$cwd/relay.toml');
  });

  test('junto al ejecutable (bin/relay.toml)', () async {
    await File('${dir.path}/zip/bin/relay.toml').writeAsString('');
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(), '${dir.path}/zip/bin/relay.toml');
  });

  test('carpeta padre: layout bin/ + raíz del zip', () async {
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(), '${dir.path}/zip/relay.toml');
  });

  test('sin archivo en ningún lado: ./relay.toml', () {
    expect(resolve(), '$cwd/relay.toml');
  });
}
