/// One running test attempt: its engine, budgets, steps, and kept failures.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../cache/recorder.dart';
import '../config.dart';
import '../engine/flutter_engine.dart';
import '../errors.dart';
import '../secrets.dart';
import 'artifacts.dart';

/// One step of the attempt, as the report records it.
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

const _attemptKey = #e2e.attempt;

final class Attempt {
  Attempt({
    required this.engine,
    required this.config,
    required this.target,
    required this.titlePath,
    required this.retry,
    required this.agentContext,
    required this.agentName,
    required this.cache,
    Duration? timeout,
  }) : startedAt = engine.now(),
       artifacts = Artifacts(engine, titlePath, retry),
       _timeout = timeout ?? config.timeout;

  static Attempt? get current => Zone.current[_attemptKey] as Attempt?;

  /// The running attempt, or a `COLLECTION_ERROR` naming [api].
  static Attempt require(String api) {
    final attempt = current;
    if (attempt == null) {
      throw TestError(TestErrorCode.collectionError, '$api can only be called while a test runs');
    }
    return attempt;
  }

  final FlutterEngine engine;
  final E2EConfig config;
  final Target target;
  final List<String> titlePath;

  /// 0 for the first attempt.
  final int retry;
  final String? agentContext;
  final String agentName;
  final CacheSession cache;
  final DateTime startedAt;
  final Artifacts artifacts;

  Duration _timeout;
  bool _slowed = false;
  final List<StepRecord> steps = [];
  final List<Object> softFailures = [];
  int _pending = 0;
  bool expectedToFail = false;
  String? expectedFailReason;

  /// Set while a hook or teardown runs on `cleanupTimeout`.
  bool inCleanup = false;

  SecretVault get vault => secretVault;
  String get platform => engine.platform;
  DateTime get deadline => startedAt.add(_timeout);
  Duration get timeout => _timeout;

  Duration get remaining {
    final left = deadline.difference(engine.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// [requested] bounded by what is left of the attempt.
  Duration bounded(Duration requested) => inCleanup || requested < remaining ? requested : remaining;

  void setTimeout(Duration timeout) {
    if (timeout <= Duration.zero) throw TestError(TestErrorCode.invalidArgument, 'a timeout must be positive');
    _timeout = timeout;
  }

  void slow() {
    if (_slowed) return;
    _slowed = true;
    _timeout = _timeout * 3;
  }

  R run<R>(R Function() body) => runZoned(body, zoneValues: {_attemptKey: this});

  /// Runs one step: records it, prints it, and counts it until awaited.
  Future<T> step<T>(String kind, String title, Future<T> Function(StepRecord record) body) async {
    final record = StepRecord(kind, title, engine.now());
    steps.add(record);
    _pending += 1;
    try {
      final value = await body(record);
      record.status = 'passed';
      return value;
    } catch (error) {
      record.status = isAgentError(error) && (error as AgentError).status == StepVerdictStatus.blocked
          ? 'blocked'
          : 'failed';
      record.error = error.toString();
      rethrow;
    } finally {
      _pending -= 1;
      record.duration = engine.now().difference(record.startedAt);
      _print(record);
    }
  }

  /// Fails the attempt with `STEP_NOT_AWAITED` when a step still runs.
  void checkAwaited() {
    if (_pending > 0) {
      throw TestError(
        TestErrorCode.stepNotAwaited,
        '$_pending step(s) still running when the test returned: await every agent, screen, and expect.poll call',
      );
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
    final error = record.error == null ? '' : '\n      ${vault.redact(record.error!.split('\n').first)}';
    debugPrint(
      '[e2e] $mark ${record.kind} ${vault.redact(record.title)} ${record.duration.inMilliseconds}ms$extra$error',
    );
  }
}
