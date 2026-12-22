// Relay identity: generates, persists 600, reopens the same,
// NIP-11 exposes only the public key. The private one is not printed even here.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

void main() {
  test(
    'generates, persists, reopens the same and NIP-11 without private',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_identidad');
      final path = '${dir.path}/relay_identidad.key';

      final first = RelayIdentity.loadOrCreate(path);
      expect(first.publicKey, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(first.npub, startsWith('npub1'));
      expect(first.npub.length, 63);
      print('generated public key: ${first.publicKey}');
      print('npub: ${first.npub}');

      if (Platform.isWindows) {
        // Without POSIX chmod: identity restricts with icacls
        // (no inheritance, current user only). Checked that
        // no access remains for Everyone or Users.
        final r = Process.runSync('icacls', [path]);
        expect(r.exitCode, 0);
        final acl = '${r.stdout}';
        print('icacls identity: $acl');
        expect(acl.contains('Everyone'), isFalse);
        expect(acl.contains(r'BUILTIN\Users'), isFalse);
      } else {
        final mode = File(path).statSync().mode & 0x1ff;
        print('identity file permissions: ${mode.toRadixString(8)}');
        expect(mode, 0x180, reason: '600 octal');
      }

      final second = RelayIdentity.loadOrCreate(path);
      expect(second.publicKey, first.publicKey, reason: 'same on reopen');
      expect(second.npub, first.npub);

      final store = SqliteStore.open('${dir.path}/relay.db');
      final relay = RelayNostr(store, identity: second);
      await relay.listen(port: 0);
      final client = HttpClient();
      final request = await client.get('127.0.0.1', relay.port, '/');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      print('NIP-11: $body');
      final info = jsonDecode(body) as Map;
      expect(info['pubkey'], first.publicKey);
      expect(info['name'], 'ndart');
      expect(info['software'], 'spacebit');
      expect(info['version'], '0.1.0');
      final private = File(path).readAsStringSync().trim();
      expect(
        body.contains(private),
        isFalse,
        reason: 'the private key does not appear in NIP-11',
      );

      client.close();
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );
}
