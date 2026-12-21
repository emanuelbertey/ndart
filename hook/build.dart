/// Build hook: bundle PREBUILT native binaries for the
/// target platform, downloaded from GitHub releases and
/// verified against the sha256 pinned in their manifest.
/// Nothing is compiled on the user's machine (same model
/// as the sqlite3 package's prebuilt binaries).
///
/// Two binaries, each soft-failing on its own:
///
/// - libndart_native (native_binaries.yaml): libsecp256k1
///   + yyjson for the Dart engine, code asset
///   'secp256k1_native.dart'. Absent, the relay signs,
///   verifies and parses JSON in pure Dart instead.
/// - libnostrc (nostrc_binaries.yaml): the nostr+c relay
///   engine written in C, code asset
///   'nostrc_engine.dart'. Absent (a platform with no
///   entry, like macOS today, a failed download, a hash
///   mismatch), the executable runs the Dart + SQLite
///   engine instead and says so at startup.
///
/// The build never breaks over either binary.
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    // Each binary fails soft on its own: losing one must
    // not lose the other.
    try {
      await _bundle(
        input,
        output,
        manifestName: 'native_binaries.yaml',
        assetName: 'secp256k1_native.dart',
        fileBaseName: 'ndart_native',
        fallbackNote: 'using the pure Dart curve',
      );
    } catch (e) {
      stderr.writeln(
        'ndart: native binary not bundled ($e); '
        'falling back to the pure Dart curve.',
      );
    }
    try {
      await _bundle(
        input,
        output,
        manifestName: 'nostrc_binaries.yaml',
        assetName: 'nostrc_engine.dart',
        fileBaseName: 'nostrc',
        fallbackNote: 'the Dart engine will run instead of nostr+c',
      );
    } catch (e) {
      stderr.writeln(
        'ndart: libnostrc not bundled ($e); '
        'the Dart engine will run instead of nostr+c.',
      );
    }
  });
}

Future<void> _bundle(
  BuildInput input,
  BuildOutputBuilder output, {
  required String manifestName,
  required String assetName,
  required String fileBaseName,
  required String fallbackNote,
}) async {
  final code = input.config.code;
  final key = '${code.targetOS.name}-${code.targetArchitecture.name}';
  final manifestFile = File.fromUri(input.packageRoot.resolve(manifestName));
  // Depend on the manifest even when nothing is bundled
  // yet (empty url/sha256 placeholders): filling in a
  // release later must retrigger this hook.
  output.dependencies.add(manifestFile.uri);
  final entry = _manifestEntry(manifestFile.readAsStringSync(), key);
  if (entry == null) {
    stderr.writeln(
      'ndart: no prebuilt $fileBaseName binary for $key in '
      '$manifestName; $fallbackNote.',
    );
    return;
  }
  final (url, expectedSha256) = entry;

  // Cache in the shared output directory, named by hash:
  // a verified binary is downloaded once per machine.
  final cacheDir = Directory.fromUri(input.outputDirectoryShared)
    ..createSync(recursive: true);
  final fileName = switch (code.targetOS) {
    OS.windows => '$fileBaseName.dll',
    OS.macOS || OS.iOS => 'lib$fileBaseName.dylib',
    _ => 'lib$fileBaseName.so',
  };
  final cached = File('${cacheDir.path}/$expectedSha256-$fileName');
  if (!cached.existsSync() ||
      sha256.convert(cached.readAsBytesSync()).toString() != expectedSha256) {
    final bytes = await _download(url);
    final actual = sha256.convert(bytes).toString();
    if (actual != expectedSha256) {
      throw StateError(
        'sha256 mismatch for $url: manifest pins '
        '$expectedSha256, download is $actual; refusing it.',
      );
    }
    cached.writeAsBytesSync(bytes, flush: true);
  }

  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: assetName,
      linkMode: DynamicLoadingBundled(),
      file: cached.uri,
    ),
  );
}

Future<List<int>> _download(String url) async {
  final uri = Uri.parse(url);
  if (uri.scheme == 'file') {
    return File.fromUri(uri).readAsBytesSync();
  }
  final client = HttpClient();
  try {
    final request = await client.getUrl(uri);
    final response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode} for $url');
    }
    return await response.fold<List<int>>(
      <int>[],
      (all, chunk) => all..addAll(chunk),
    );
  } finally {
    client.close(force: true);
  }
}

/// Reads one `os-arch:` entry (url + sha256) from the
/// manifest. The file is a small YAML subset written by
/// hand in this repo:
///
///   binaries:
///     linux-x64:
///       url: https://...
///       sha256: abc...
///
/// Returns null when the platform has no entry or the
/// entry is incomplete (an empty url/sha256 means "not
/// published yet", which is a normal state, not an error).
(String, String)? _manifestEntry(String yaml, String key) {
  String? url;
  String? sha;
  var inEntry = false;
  for (final rawLine in const LineSplitter().convert(yaml)) {
    final line = rawLine.split('#').first.trimRight();
    if (line.trim().isEmpty) continue;
    final indent = line.length - line.trimLeft().length;
    final text = line.trim();
    if (indent == 2 && text.endsWith(':')) {
      inEntry = text.substring(0, text.length - 1) == key;
      continue;
    }
    if (!inEntry || indent != 4) continue;
    if (text.startsWith('url:')) {
      url = text.substring(4).trim();
    } else if (text.startsWith('sha256:')) {
      sha = text.substring(7).trim().toLowerCase();
    }
  }
  if (url == null || url.isEmpty || sha == null || sha.length != 64) {
    return null;
  }
  return (url, sha);
}
