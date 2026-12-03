/// The host side of a device run under `flutter drive`: it receives the
/// report and the replay-cache entries the device recorded, and writes them
/// into the project, as the npm package's runner does.
///
/// ```dart
/// // test_driver/integration_test.dart
/// import 'package:e2e_flutter/driver.dart';
///
/// Future<void> main() => e2eDriver();
/// ```
///
/// ```bash
/// flutter drive --driver=test_driver/integration_test.dart \
///   --target=integration_test/app_e2e_test.dart -d <device>
/// ```
library;

import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

/// Runs the device tests and writes `.e2e/report.json` and the cache entries
/// into `.e2e/cache/entries.json` (or [cacheFile]).
Future<void> e2eDriver({String output = '.e2e', String? cacheFile}) => integrationDriver(
  responseDataCallback: (data) async {
    final e2e = data?['e2e'];
    if (e2e is! Map) return;
    final report = File('$output/report.json');
    report.parent.createSync(recursive: true);
    report.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(e2e));
    final changes = e2e['cache'];
    if (changes is Map && changes.isNotEmpty) {
      final written = mergeCacheEntries(
        File(cacheFile ?? '$output/cache/entries.json'),
        changes.cast<String, Object?>(),
      );
      stdout.writeln(
        '[e2e] cache: $written entr${written == 1 ? 'y' : 'ies'} updated in ${cacheFile ?? '$output/cache/entries.json'}',
      );
    }
    stdout.writeln('[e2e] report: ${report.path}');
  },
);

/// Merges [changes] (key to entry JSON, `null` to delete) into [file].
int mergeCacheEntries(File file, Map<String, Object?> changes) {
  final entries = <String, Object?>{};
  if (file.existsSync()) {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is Map) entries.addAll(decoded.cast<String, Object?>());
  }
  for (final MapEntry(:key, :value) in changes.entries) {
    if (value == null) {
      entries.remove(key);
    } else {
      entries[key] = value is String ? jsonDecode(value) : value;
    }
  }
  final sorted = Map.fromEntries(entries.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(sorted)}\n');
  return changes.length;
}
