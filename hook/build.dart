/// Build hook: bundle a PREBUILT libsecp256k1 binary for
/// the target platform, downloaded from the ndart GitHub
/// releases and verified against the sha256 pinned in
/// native_binaries.yaml. Nothing is compiled on the
/// user's machine (same model as the sqlite3 package's
/// prebuilt binaries).
///
/// Every failure is soft: no manifest entry for the
/// platform, no network, a hash mismatch — the hook emits
/// no code asset, lib/secp256k1_native.dart reports itself
/// unavailable, and the relay signs/verifies with the pure
/// Dart curve instead. The build never breaks over this.
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    try {
      await _bundle(input, output);
    } catch (e) {
      // Soft failure by design: Dart curve fallback.
      stderr.writeln(
        'ndart: native binary not bundled ($e); '
        'falling back to the pure Dart curve.',
      );
    }
  });
}

Future<void> _bundle(BuildInput input, BuildOutputBuilder output) async {
  final code = input.config.code;
  final key = '${code.targetOS.name}-${code.targetArchitecture.name}';
  final manifestFile = File.fromUri(
    input.packageRoot.resolve('native_binaries.yaml'),
  );
  final entry = _manifestEntry(manifestFile.readAsStringSync(), key);
  if (entry == null) {
    stderr.writeln(
      'ndart: no prebuilt native binary for $key in '
      'native_binaries.yaml; using the pure Dart curve.',
    );
    return;
  }
  final (url, expectedSha256) = entry;

  // Cache in the shared output directory, named by hash:
  // a verified binary is downloaded once per machine.
  final cacheDir = Directory.fromUri(input.outputDirectoryShared)
    ..createSync(recursive: true);
  final fileName = switch (code.targetOS) {
    OS.windows => 'ndart_native.dll',
    OS.macOS || OS.iOS => 'libndart_native.dylib',
    _ => 'libndart_native.so',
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
      name: 'secp256k1_native.dart',
      linkMode: DynamicLoadingBundled(),
      file: cached.uri,
    ),
  );
  output.dependencies.add(manifestFile.uri);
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
