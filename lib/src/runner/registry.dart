/// `test`, `describe`, and the hooks, registered on `flutter_test` so the
/// suite runs under `flutter test integration_test` on a device.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' as ft;
import 'package:integration_test/integration_test.dart';

import '../cache/recorder.dart';
import '../cache/store.dart';
import '../config.dart';
import '../engine/flutter_engine.dart';
import '../errors.dart';
import '../request.dart';
import 'artifacts.dart';
import 'attempt.dart';
import 'fixtures.dart';

typedef TestFn = FutureOr<void> Function(Fixtures fixtures);
typedef HookFn = FutureOr<void> Function(Fixtures fixtures);

/// Options of one `test` or `describe` layer.
final class _Options {
  const _Options({
    this.timeout,
    this.retries,
    this.tags = const [],
    this.skip,
    this.fail,
    this.only = false,
    this.platforms,
    this.agentContext,
    this.agent,
  });

  final Duration? timeout;
  final int? retries;
  final List<String> tags;

  /// `true` or a reason.
  final Object? skip;
  final Object? fail;
  final bool only;
  final List<String>? platforms;
  final String? agentContext;
  final String? agent;

  static void check({int? retries, List<String>? tags, Object? skip, Object? fail, List<String>? platforms}) {
    if (retries != null && (retries < 0 || retries > 10))
      throw TestError(TestErrorCode.invalidArgument, 'retries is 0 through 10');
    for (final tag in tags ?? const <String>[]) {
      if (tag.trim().isEmpty || tag.contains(',') || tag.trim() != tag) {
        throw TestError(
          TestErrorCode.invalidArgument,
          'a tag is a name with no comma and no surrounding whitespace: "$tag"',
        );
      }
    }
    for (final value in [skip, fail]) {
      if (value != null && value is! bool && value is! String) {
        throw TestError(TestErrorCode.invalidArgument, 'skip and fail take a bool or a reason String');
      }
    }
    for (final platform in platforms ?? const <String>[]) {
      if (platform != 'ios' && platform != 'android') {
        throw TestError(TestErrorCode.invalidArgument, 'platforms are "ios" and "android", got "$platform"');
      }
    }
  }
}

final class _Suite {
  _Suite(this.title, this.options, this.parent);
  final String title;
  final _Options options;
  final _Suite? parent;
  final List<HookFn> beforeEach = [];
  final List<HookFn> afterEach = [];

  List<_Suite> get chain => [if (parent != null) ...parent!.chain, this];
  List<String> get titlePath => [
    for (final s in chain)
      if (s.title.isNotEmpty) s.title,
  ];
}

final _root = _Suite('', const _Options(), null);
_Suite _current = _root;

/// The state of a whole run: results for the report, cache changes.
final class _Run {
  final List<Map<String, Object?>> results = [];
  final Map<String, CacheStore> stores = {};
  bool finishing = false;
}

final _run = _Run();
bool _finishRegistered = false;

/// Installs the binding and the end-of-run report once.
void prepareRun() {
  if (!_isHostUnitTest) IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (_finishRegistered) return;
  _finishRegistered = true;
  ft.tearDownAll(_finish);
}

bool get _isHostUnitTest => !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

Future<void> _finish() async {
  final cache = <String, String?>{};
  for (final store in _run.stores.values) {
    if (store is BundledCacheStore) cache.addAll(store.changes);
  }
  final passed = _run.results.where((r) => r['status'] == 'passed').length;
  final failed = _run.results.where((r) => r['status'] == 'failed').length;
  final skipped = _run.results.where((r) => r['status'] == 'skipped').length;
  debugPrint('[e2e] $passed passed, $failed failed, $skipped skipped');
  final report = {
    'version': 1,
    'summary': {'passed': passed, 'failed': failed, 'skipped': skipped},
    'tests': _run.results,
    if (cache.isNotEmpty) 'cache': cache,
  };
  final binding = ft.TestWidgetsFlutterBinding.instance;
  if (binding is IntegrationTestWidgetsFlutterBinding) {
    binding.reportData = {...?binding.reportData, 'e2e': report};
  } else {
    final file = File('${resultsRoot().parent.path}/report.json');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  }
}

Set<String> get _tagFilter {
  const raw = String.fromEnvironment('E2E_TAG');
  return raw.isEmpty ? const {} : raw.split(',').map((t) => t.trim()).toSet();
}

void _declareGroup(
  String title,
  void Function() body, {
  Duration? timeout,
  int? retries,
  List<String> tags = const [],
  Object? skip,
  Object? fail,
  bool only = false,
  List<String>? platforms,
  String? agentContext,
  String? agent,
  bool serial = false,
  bool? parallel,
}) {
  _Options.check(retries: retries, tags: tags, skip: skip, fail: fail, platforms: platforms);
  if (serial && fail != null) throw TestError(TestErrorCode.collectionError, 'fail is not allowed on a serial group');
  final suite = _Suite(
    title,
    _Options(
      timeout: timeout,
      retries: retries,
      tags: tags,
      skip: skip,
      fail: fail,
      only: only,
      platforms: platforms,
      agentContext: agentContext,
      agent: agent,
    ),
    _current,
  );
  final previous = _current;
  ft.group(title, () {
    _current = suite;
    try {
      final result = (body as dynamic)();
      if (result is Future) throw TestError(TestErrorCode.collectionError, 'a describe body must be synchronous');
    } finally {
      _current = previous;
    }
  });
}

/// The `describe` function and its members.
final class DescribeApi {
  const DescribeApi._();

  /// Declares a group. Options go as named arguments before or after the
  /// body: `describe('billing', tags: ['billing'], () { ... })`.
  void call(
    String title,
    void Function() body, {
    Duration? timeout,
    int? retries,
    List<String> tags = const [],
    Object? skip,
    Object? fail,
    bool only = false,
    List<String>? platforms,
    String? agentContext,
    String? agent,
    bool serial = false,
    bool? parallel,
  }) => _declareGroup(
    title,
    body,
    timeout: timeout,
    retries: retries,
    tags: tags,
    skip: skip,
    fail: fail,
    only: only,
    platforms: platforms,
    agentContext: agentContext,
    agent: agent,
    serial: serial,
    parallel: parallel,
  );

  /// A focused group.
  void only(String title, void Function() body, {List<String> tags = const [], Duration? timeout, int? retries}) =>
      _declareGroup(title, body, only: true, tags: tags, timeout: timeout, retries: retries);

  /// A group whose tests are expected to fail.
  void fail(String title, void Function() body, {List<String> tags = const [], Duration? timeout}) =>
      _declareGroup(title, body, fail: true, tags: tags, timeout: timeout);

  /// Tests of one file run in order on the one device, so `parallel` is
  /// accepted and has no effect.
  void configure({bool? parallel}) {}
}

/// The `describe` function.
const describe = DescribeApi._();

/// Registers a hook that runs after the test's fixtures are set up.
void beforeEach(HookFn fn) => _current.beforeEach.add(fn);

/// Registers a hook that runs before the test's fixtures are torn down,
/// on `cleanupTimeout`, also when the test failed.
void afterEach(HookFn fn) => _current.afterEach.add(fn);

/// Registers a suite setup hook with the worker fixtures.
void beforeAll(HookFn fn) => ft.setUpAll(() => fn(_workerFixtures()));

/// Registers a suite teardown hook with the worker fixtures.
void afterAll(HookFn fn) => ft.tearDownAll(() => fn(_workerFixtures()));

Fixtures _workerFixtures() =>
    Fixtures.internal(attempt: null, platform: _platform, request: APIRequest(), values: Map.of(_workerValues));

final Map<String, Object?> _workerValues = {};

String get _platform => switch (defaultTargetPlatform) {
  TargetPlatform.iOS => 'ios',
  TargetPlatform.android => 'android',
  _ => defaultTargetPlatform.name,
};

/// Thrown out of a body by `test.skip()` / `test.fixme()`.
Never _skipNow(String? reason, {bool fixme = false}) => throw TestSkipped(reason, fixme: fixme);

/// The `test` function and its members. Call it as `test('title', (f) async { ... })`;
/// options go as named arguments: `test('upgrades', retries: 2, (f) async { ... })`.
final class TestApi {
  const TestApi._(this._fixtures);

  /// Fixture definitions this `test` carries, in declaration order.
  final Map<String, Fixture<Object?>> _fixtures;

  /// Registers one test.
  void call(
    String title,
    TestFn fn, {
    Duration? timeout,
    int? retries,
    List<String> tags = const [],
    Object? skip,
    Object? fail,
    bool only = false,
    List<String>? platforms,
    String? agentContext,
    String? agent,
  }) {
    _Options.check(retries: retries, tags: tags, skip: skip, fail: fail, platforms: platforms);
    _register(
      title,
      fn,
      _Options(
        timeout: timeout,
        retries: retries,
        tags: tags,
        skip: skip,
        fail: fail,
        only: only,
        platforms: platforms,
        agentContext: agentContext,
        agent: agent,
      ),
    );
  }

  /// `test.skip('title', fn)` registers a skipped test; inside a running test,
  /// `test.skip()`, `test.skip(reason)`, or `test.skip(condition, reason)`
  /// stops it as skipped.
  void skip([Object? titleOrCondition, Object? fnOrReason]) {
    if (titleOrCondition is String && fnOrReason is Function) {
      return call(titleOrCondition, fnOrReason as TestFn, skip: true);
    }
    _runtime('test.skip');
    final (condition, reason) = _conditionAndReason(titleOrCondition, fnOrReason);
    if (condition) _skipNow(reason);
  }

  /// `test.fixme('title', fn)` registers a skipped test marked fixme; inside a
  /// running test it skips as fixme.
  void fixme([Object? titleOrCondition, Object? fnOrReason]) {
    if (titleOrCondition is String && fnOrReason is Function) {
      return call(titleOrCondition, fnOrReason as TestFn, skip: 'fixme');
    }
    _runtime('test.fixme');
    final (condition, reason) = _conditionAndReason(titleOrCondition, fnOrReason);
    if (condition) _skipNow(reason == null || reason.trim().isEmpty ? 'fixme' : 'fixme: $reason', fixme: true);
  }

  /// `test.fail('title', fn)` registers a test expected to fail; inside a
  /// running test it marks it so: a failure passes it, a pass fails it with
  /// `UNEXPECTED_PASS`.
  void fail([Object? titleOrCondition, Object? fnOrReason]) {
    if (titleOrCondition is String && fnOrReason is Function) {
      return call(titleOrCondition, fnOrReason as TestFn, fail: true);
    }
    final attempt = _runtime('test.fail');
    final (condition, reason) = _conditionAndReason(titleOrCondition, fnOrReason);
    if (condition) {
      attempt.expectedToFail = true;
      attempt.expectedFailReason = reason;
    }
  }

  /// Triples the running test's timeout, once.
  void slow([Object? condition, String? reason]) {
    final attempt = _runtime('test.slow');
    final (holds, _) = _conditionAndReason(condition, reason);
    if (holds) attempt.slow();
  }

  /// Gives the running test a timeout counted from its start.
  void setTimeout(Duration timeout) => _runtime('test.setTimeout').setTimeout(timeout);

  /// Registers an unfinished test, reported as skipped with reason `todo`.
  void todo(String title) => ft.testWidgets(_title(title), (_) async {}, skip: true);

  /// Registers one focused test.
  void only(String title, TestFn fn) => call(title, fn, only: true);

  /// A `test` that skips its tests when [condition] is true.
  ConditionalTest skipIf(bool condition) => ConditionalTest(this, condition);

  /// A `test` that skips its tests unless [condition] is true.
  ConditionalTest runIf(bool condition) => ConditionalTest(this, !condition);

  /// One test per row, titled from the row: `$name` reads a map row, `%s`,
  /// `%d`, `%i`, `%f`, `%j` take a list row's items, `%#` is the index.
  /// The body takes the row, then the fixtures.
  EachTest<R> each<R>(List<R> rows) {
    if (rows.isEmpty) throw TestError(TestErrorCode.collectionError, 'test.each needs at least one row');
    return EachTest<R>(this, rows);
  }

  /// A new `test` with [fixtures] on top of the ones it already has. A name
  /// that exists (built-in ones included) is overridden; inside the
  /// definition the name still reads the fixture it extends.
  TestApi extend(Map<String, Fixture<Object?>> fixtures) {
    final merged = {..._fixtures};
    for (final MapEntry(:key, :value) in fixtures.entries) {
      merged.remove(key);
      merged[key] = value;
      if (value.scope == FixtureScope.worker) _registerWorkerFixture(key, value);
    }
    return TestApi._(merged);
  }

  /// `test.describe`, the same as [describe].
  DescribeApi get describe => const DescribeApi._();

  void beforeEach(HookFn fn) => _current.beforeEach.add(fn);
  void afterEach(HookFn fn) => _current.afterEach.add(fn);
  void beforeAll(HookFn fn) => ft.setUpAll(() => fn(_workerFixtures()));
  void afterAll(HookFn fn) => ft.tearDownAll(() => fn(_workerFixtures()));

  static Attempt _runtime(String api) {
    final attempt = Attempt.current;
    if (attempt == null) {
      throw TestError(
        TestErrorCode.collectionError,
        '$api(condition, reason) can only be called while a test runs; use the option at collection',
      );
    }
    return attempt;
  }

  static (bool, String?) _conditionAndReason(Object? a, Object? b) {
    if (a == null) return (true, b as String?);
    if (a is bool) return (a, b as String?);
    if (a is String) return (true, a);
    throw TestError(TestErrorCode.invalidArgument, 'the condition is a bool, got ${a.runtimeType}');
  }

  static String _title(String title) => title;

  void _register(String title, TestFn fn, _Options options) {
    if (title.trim().isEmpty) throw TestError(TestErrorCode.collectionError, 'a test needs a title');
    final suite = _current;
    final layers = [for (final s in suite.chain) s.options, options];
    final config = activeConfig;
    final platforms = layers.reversed.map((o) => o.platforms).whereType<List<String>>().firstOrNull;
    final tags = {for (final o in layers) ...o.tags};
    final skipLayer = layers.map((o) => o.skip).where((s) => s != null && s != false).firstOrNull;
    final failLayer = layers.reversed.map((o) => o.fail).where((s) => s != null && s != false).firstOrNull;
    final timeout = layers.reversed.map((o) => o.timeout).whereType<Duration>().firstOrNull ?? config.timeout;
    final retries = layers.reversed.map((o) => o.retries).whereType<int>().firstOrNull ?? config.resolvedRetries;
    final agentName = layers.reversed.map((o) => o.agent).whereType<String>().firstOrNull ?? 'default';
    final context = [for (final o in layers) ?o.agentContext].join('\n\n');
    final focused = layers.any((o) => o.only);
    if (focused && config.isCI) throw TestError('ONLY_IN_CI', 'test.only is rejected in CI: $title');
    final filter = _tagFilter;
    final platformSkip = platforms != null && !platforms.contains(_platform);
    final tagSkip = filter.isNotEmpty && !tags.any(filter.contains);
    final titlePath = [...suite.titlePath, title];
    final hooks = (
      before: [for (final s in suite.chain) ...s.beforeEach],
      after: [for (final s in suite.chain.reversed) ...s.afterEach.reversed],
    );
    var retry = 0;
    ft.testWidgets(
      title,
      skip: skipLayer != null || platformSkip || tagSkip,
      tags: tags.isEmpty ? null : tags.toList(),
      retry: retries,
      timeout: ft.Timeout(timeout * 2 + config.cleanupTimeout + const Duration(seconds: 30)),
      (tester) async {
        final attemptIndex = retry++;
        await _runAttempt(
          tester: tester,
          config: config,
          titlePath: titlePath,
          retry: attemptIndex,
          timeout: timeout,
          agentName: agentName,
          agentContext: context.isEmpty ? null : context,
          expectedFail: failLayer,
          hooks: hooks,
          fixtures: _fixtures,
          body: fn,
          lastTry: attemptIndex >= retries,
        );
      },
    );
  }

  void _registerWorkerFixture(String name, Fixture<Object?> fixture) {
    ActiveFixture? active;
    ft.setUpAll(() async {
      final fixtures = _workerFixtures();
      active = await setUpFixture(name, fixture, fixtures);
      _workerValues[name] = fixtures.values[name];
    });
    ft.tearDownAll(() async {
      await active?.teardown();
      _workerValues.remove(name);
    });
  }
}

final class ConditionalTest {
  const ConditionalTest(this._test, this._skip);
  final TestApi _test;
  final bool _skip;

  void call(
    String title,
    TestFn fn, {
    Duration? timeout,
    int? retries,
    List<String> tags = const [],
    List<String>? platforms,
  }) => _test.call(
    title,
    fn,
    timeout: timeout,
    retries: retries,
    tags: tags,
    platforms: platforms,
    skip: _skip ? true : null,
  );
}

final class EachTest<R> {
  const EachTest(this._test, this._rows);
  final TestApi _test;
  final List<R> _rows;

  void call(
    String title,
    FutureOr<void> Function(R row, Fixtures fixtures) fn, {
    Duration? timeout,
    int? retries,
    List<String> tags = const [],
  }) {
    final seen = <String>{};
    for (final (index, row) in _rows.indexed) {
      final formatted = formatEachTitle(title, row, index);
      if (!seen.add(formatted))
        throw TestError(TestErrorCode.collectionError, 'test.each rows format to the same title: "$formatted"');
      _test.call(formatted, (f) => fn(row, f), timeout: timeout, retries: retries, tags: tags);
    }
  }
}

/// A `test.each` title for one row.
String formatEachTitle(String title, Object? row, int index) {
  var out = title.replaceAll('%%', '\u0000').replaceAll('%#', '$index').replaceAll(r'%$', '${index + 1}');
  if (row is Map) {
    out = out.replaceAllMapped(RegExp(r'\$([A-Za-z_][\w.]*)'), (m) {
      Object? value = row;
      for (final key in m.group(1)!.split('.')) {
        value = value is Map ? value[key] : null;
      }
      return value is String ? value : jsonEncode(value);
    });
  }
  final items = row is List ? row : [row];
  var next = 0;
  out = out.replaceAllMapped(RegExp('%[sdifjo]'), (m) {
    if (next >= items.length) return m.group(0)!;
    final item = items[next++];
    return switch (m.group(0)) {
      '%d' || '%i' => item is num ? '${item.toInt()}' : '$item',
      '%f' => '$item',
      '%j' || '%o' => jsonEncode(item),
      _ => item is String ? item : '$item',
    };
  });
  return out.replaceAll('\u0000', '%');
}

/// The `test` function.
const test = TestApi._({});

Future<void> _runAttempt({
  required ft.WidgetTester tester,
  required E2EConfig config,
  required List<String> titlePath,
  required int retry,
  required Duration timeout,
  required String agentName,
  required String? agentContext,
  required Object? expectedFail,
  required ({List<HookFn> before, List<HookFn> after}) hooks,
  required Map<String, Fixture<Object?>> fixtures,
  required TestFn body,
  required bool lastTry,
}) async {
  final platform = _platform;
  final target = config.selectTarget(platform);
  final engine = FlutterEngine(tester, launcher: target.app.launcher, bundleId: target.app.bundleId);
  final store = config.cache.store ?? _run.stores.putIfAbsent('default', defaultCacheStore);
  final identity = target.app.identity ?? target.app.bundleId ?? target.name ?? 'app';
  final cache = config.cacheMode == CacheMode.off
      ? CacheSession.off()
      : CacheSession(
          store: store,
          mode: config.cacheMode,
          strict: config.cache.strict || const bool.fromEnvironment('E2E_STRICT_CACHE'),
          identity: '$identity|${target.app.environment}|$platform',
        );
  final attempt = Attempt(
    engine: engine,
    config: config,
    target: target,
    titlePath: titlePath,
    retry: retry,
    agentContext: agentContext,
    agentName: agentName,
    cache: cache,
    timeout: timeout,
  );
  if (expectedFail != null) {
    attempt.expectedToFail = true;
    attempt.expectedFailReason = expectedFail is String ? expectedFail : null;
  }
  final started = DateTime.now();
  Object? error;
  StackTrace? stack;
  var skipped = false;
  String? skipReason;
  await attempt.run(() async {
    final f = Fixtures.internal(
      attempt: attempt,
      platform: platform,
      request: APIRequest(),
      values: Map.of(_workerValues),
    );
    final active = <ActiveFixture>[];
    try {
      for (final MapEntry(:key, :value) in fixtures.entries) {
        if (value.scope == FixtureScope.worker) continue;
        active.add(await setUpFixture(key, value, f));
      }
      for (final hook in hooks.before) {
        await hook(f);
      }
      await body(f);
      attempt.checkAwaited();
      if (engine.now().isAfter(attempt.deadline)) {
        throw TestError(TestErrorCode.testTimeout, 'the test ran past its ${attempt.timeout.inMilliseconds}ms timeout');
      }
      if (attempt.softFailures.isNotEmpty) {
        throw AgentError(
          AgentErrorCode.assertionFailed,
          '${attempt.softFailures.length} soft assertion(s) failed:\n${attempt.softFailures.map((e) => '- $e').join('\n')}',
          status: StepVerdictStatus.failed,
        );
      }
    } on TestSkipped catch (skip) {
      skipped = true;
      skipReason = skip.reason;
    } catch (e, s) {
      error = e;
      stack = s;
    } finally {
      attempt.inCleanup = true;
      for (final hook in hooks.after) {
        try {
          await Future.sync(() => hook(f));
        } catch (e, s) {
          error ??= e;
          stack ??= s;
        }
      }
      for (final fixture in active.reversed) {
        try {
          await fixture.teardown();
        } catch (e, s) {
          error ??= e;
          stack ??= s;
        }
      }
      engine.resetDeviceSettings();
      engine.dispose();
    }
  });
  var status = skipped ? 'skipped' : (error == null ? 'passed' : 'failed');
  if (!skipped && attempt.expectedToFail) {
    if (error == null) {
      status = 'failed';
      error = TestError(
        TestErrorCode.unexpectedPass,
        'the test was expected to fail${attempt.expectedFailReason == null ? '' : ' (${attempt.expectedFailReason})'} but passed',
      );
    } else {
      debugPrint('[e2e] expected failure: $error');
      status = 'passed';
      error = null;
    }
  }
  if (status == 'passed' && !skipped) {
    final written = await engine.runAsync(cache.commit);
    if (written > 0) debugPrint('[e2e] cache: recorded $written step(s)');
  }
  if (status != 'failed' || lastTry) {
    _run.results.add({
      'title': titlePath.join(' > '),
      'status': status,
      'retry': retry,
      'durationMs': DateTime.now().difference(started).inMilliseconds,
      'skipReason': ?skipReason,
      if (error != null) 'error': attempt.vault.redact(error.toString()),
      'steps': [for (final s in attempt.steps) s.toJson()],
      if (attempt.artifacts.written.isNotEmpty) 'attachments': attempt.artifacts.written,
    });
  }
  if (skipped) {
    ft.markTestSkipped(skipReason ?? 'skipped');
    return;
  }
  if (error != null) Error.throwWithStackTrace(error!, stack ?? StackTrace.current);
}
