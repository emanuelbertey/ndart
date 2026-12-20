/// relay.toml resolution (Windows double click without moving
/// files): RELAY_CONFIG wins; else ./relay.toml; else
/// next to the executable; else in its parent folder (layout
/// bin/ndart.exe + relay.toml at the zip root).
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

  test('RELAY_CONFIG wins over everything, exists or not', () async {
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

  test('./relay.toml beats the zip one', () async {
    await File('$cwd/relay.toml').writeAsString('');
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(), '$cwd/relay.toml');
  });

  test('next to the executable (bin/relay.toml)', () async {
    await File('${dir.path}/zip/bin/relay.toml').writeAsString('');
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(), '${dir.path}/zip/bin/relay.toml');
  });

  test('parent folder: bin/ layout + zip root', () async {
    await File('${dir.path}/zip/relay.toml').writeAsString('');
    expect(resolve(), '${dir.path}/zip/relay.toml');
  });

  test('no file anywhere: ./relay.toml', () {
    expect(resolve(), '$cwd/relay.toml');
  });
}
