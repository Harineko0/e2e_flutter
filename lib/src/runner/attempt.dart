/// What one [Agent] runs inside: its engine, cache, secrets, and the steps
/// it has taken in the current test.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' show TestWidgetsFlutterBinding;
import 'package:integration_test/integration_test.dart';

import '../cache/recorder.dart';
import '../cache/store.dart';
import '../config.dart';
import '../engine/flutter_engine.dart';
import '../errors.dart';
import '../secrets.dart';
import 'artifacts.dart';

/// One step, as the report records it.
final class StepRecord {
  StepRecord(this.kind, this.title, this.startedAt);
  final String kind;
  final String title;
  final DateTime startedAt;
  Duration duration = Duration.zero;
  String status = 'running';
  String? error;
  Map<String, Object?> data = {};

  Map<String, Object?> toJson() => {
    'kind': kind,
    'title': title,
    'status': status,
    'durationMs': duration.inMilliseconds,
    if (error != null) 'error': error,
    if (data.isNotEmpty) 'data': data,
  };
}

final class Attempt {
  Attempt({required this.engine, required this.config, required this.titlePath, required this.cache})
    : artifacts = Artifacts(engine, titlePath, 0);

  final FlutterEngine engine;
  final E2EConfig config;
  final List<String> titlePath;
  final CacheSession cache;
  final Artifacts artifacts;
  final List<StepRecord> steps = [];

  SecretVault get vault => secretVault;
  String get platform => engine.platform;

  /// [requested] as is: a step's deadline is its own, the test's is flutter_test's.
  Duration bounded(Duration requested) => requested;

  /// Runs one step: records it, prints it, and reports it.
  Future<T> step<T>(String kind, String title, Future<T> Function(StepRecord record) body) async {
    final record = StepRecord(kind, title, DateTime.now());
    final stopwatch = Stopwatch()..start();
    steps.add(record);
    try {
      final value = await body(record);
      record.status = 'passed';
      return value;
    } catch (error) {
      record.status = isAgentError(error) && (error as AgentError).status == StepVerdictStatus.blocked
          ? 'blocked'
          : 'failed';
      record.error = vault.redact(error.toString());
      rethrow;
    } finally {
      record.duration = stopwatch.elapsed;
      _print(record);
      _report(this);
    }
  }

  void _print(StepRecord record) {
    final mark = switch (record.status) {
      'passed' => '✓',
      'blocked' => '⊘',
      _ => '✗',
    };
    final extra = record.data.isEmpty
        ? ''
        : ' (${record.data.entries.where((e) => e.value != null).map((e) => '${e.key}: ${e.value}').join(', ')})';
    final error = record.error == null ? '' : '\n      ${record.error!.split('\n').first}';
    debugPrint(
      '[e2e] $mark ${record.kind} ${vault.redact(record.title)} ${record.duration.inMilliseconds}ms$extra$error',
    );
  }
}

/// The steps of every test so far, by test, and the cache entries a device
/// recorded: what `e2eDriver()` writes to `.e2e/report.json` and
/// `.e2e/cache/entries.json` on the host.
final Map<String, List<Map<String, Object?>>> _steps = {};
final Set<BundledCacheStore> _bundled = {};

void _report(Attempt attempt) {
  final store = attempt.cache.store;
  if (store is BundledCacheStore) _bundled.add(store);
  _steps[attempt.titlePath.join(' > ')] = [
    for (final run in _attemptsByTitle[attempt.titlePath.join(' > ')] ?? {attempt})
      for (final s in run.steps) s.toJson(),
  ];
  final binding = TestWidgetsFlutterBinding.instance;
  if (binding is! IntegrationTestWidgetsFlutterBinding) return;
  final cache = <String, String?>{for (final store in _bundled) ...store.changes};
  binding.reportData = {
    ...?binding.reportData,
    'e2e': {
      'version': 2,
      'tests': [
        for (final MapEntry(:key, :value) in _steps.entries) {'title': key, 'steps': value},
      ],
      if (cache.isNotEmpty) 'cache': cache,
    },
  };
}

/// Every agent of a test reports into the same entry.
final Map<String, Set<Attempt>> _attemptsByTitle = {};

void registerAttempt(Attempt attempt) => (_attemptsByTitle[attempt.titlePath.join(' > ')] ??= {}).add(attempt);
