// Amortized pruning of HTTP buckets per IP: past 4,096 IPs
// every request scanned the whole map looking for inactive ones, and
// rotating IPs (banco/bench_http_ips.py) that O(n) scan per
// GET competed with honest REQs on the main thread.
// Now it scans at most once per second; pruning late
// does not change decisions (refilled bucket = new bucket).
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/session.dart';
import 'package:test/test.dart';

void main() {
  test('HTTP bucket pruning is amortized and prunes at the end', () async {
    final dir = await Directory.systemTemp.createTemp('relay_http_ips');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Inactivity = burst/perSecond = 2 s. With 20 ms (2/100)
    // the test was a race: filling 5,000 IPs with an expect
    // per lap takes longer than that on a loaded VM, the amortized
    // pruning ran mid-fill and deleted the first ones
    // (1,764-4,086 remained, not >4,096). With 2 s the fill
    // goes in whole and the final pruning only waits that long.
    final session = Session(
      store,
      verificationWorkers: 0,
      httpBurst: 2,
      httpPerSecond: 1,
    );
    for (var i = 0; i < 5000; i++) {
      expect(session.allowHttp('10.${i >> 8}.${i & 255}.1'), isTrue);
    }
    final afterFill = session.httpBucketCount;
    expect(afterFill, greaterThan(4096));

    // Just filled: no bucket reached 2 s of
    // inactivity, so even if a scan is due none leaves;
    // the new IP is added.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(session.allowHttp('10.250.0.1'), isTrue);
    expect(session.httpBucketCount, afterFill + 1);

    // After the 2 s of inactivity (and the amortization second
    // since the last pruning), the next request
    // does prune: only recent IPs remain.
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    expect(session.allowHttp('10.251.0.1'), isTrue);
    expect(session.httpBucketCount, lessThan(10));

    // And a known IP's bucket still limits the same:
    // burst 2, the third in a row does not get in.
    expect(session.allowHttp('10.252.0.1'), isTrue);
    expect(session.allowHttp('10.252.0.1'), isTrue);
    expect(session.allowHttp('10.252.0.1'), isFalse);

    store.close();
    await dir.delete(recursive: true);
  });
}
