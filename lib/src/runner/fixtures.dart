/// Test fixtures: the built-in ones (`agent`, `app`, `screen`, `device`,
/// `platform`, `request`) and the ones `test.extend` adds.
library;

import 'dart:async';

import '../agent/agent.dart';
import '../errors.dart';
import '../locator/locator.dart';
import '../request.dart';
import 'app.dart';
import 'attempt.dart';

/// Where a fixture lives: one test attempt, or the whole file's run.
enum FixtureScope { test, worker }

/// The body of a fixture: set up, hand the value to [use], tear down after
/// `use` returns.
typedef FixtureFn<T> = Future<void> Function(Fixtures fixtures, Future<void> Function(T value) use);

/// A fixture definition for `test.extend`.
final class Fixture<T> {
  const Fixture(this.fn, {this.scope = FixtureScope.test, this.auto = false});
  final FixtureFn<T> fn;
  final FixtureScope scope;

  /// Kept for parity with the npm package: every fixture of a `test` object
  /// is set up for each of its tests, in declaration order.
  final bool auto;
}

/// What a test and its hooks receive. Destructure what the body uses:
/// `final Fixtures(:app, :agent, :screen) = f;`
class Fixtures {
  Fixtures.internal({
    required Attempt? attempt,
    required this.platform,
    required this.request,
    Map<String, Object?>? values,
  }) : _attempt = attempt,
       values = values ?? {};

  final Attempt? _attempt;

  /// The target's platform label: `ios` or `android`.
  final String platform;

  /// HTTP calls, each one a step.
  final APIRequest request;

  /// Fixture values by name: the ones `test.extend` set up, and overrides.
  final Map<String, Object?> values;

  Attempt get _running {
    final attempt = _attempt;
    if (attempt == null) {
      throw TestError(
        TestErrorCode.collectionError,
        'beforeAll and afterAll hooks get worker fixtures only: platform, request, and worker fixtures',
      );
    }
    return attempt;
  }

  Agent? _agent;
  App? _app;
  Screen? _screen;
  Device? _device;

  /// Agent steps. Acquiring it without a configured model is `MODEL_UNAVAILABLE`.
  Agent get agent {
    final override = values['agent'];
    if (override is Agent) return override;
    return _agent ??= _createAgent();
  }

  Agent _createAgent() {
    final attempt = _running;
    if (attempt.config.agents.isEmpty) {
      throw AgentError(
        AgentErrorCode.modelUnavailable,
        'no agent is configured: add agents: {"default": AgentConfig(model: ...)} to the config',
      );
    }
    return Agent(attempt, attempt.config, attempt.agentName);
  }

  /// App lifecycle: open, restart, clear state, back, screenshot.
  App get app => values['app'] as App? ?? (_app ??= App(_running));

  /// Semantic queries and the actions on their matches.
  Screen get screen => values['screen'] as Screen? ?? (_screen ??= Screen());

  /// Device settings with no model call.
  Device get device => values['device'] as Device? ?? (_device ??= Device(_running));

  /// The running test's title path, retry, and controls.
  TestInfo get testInfo => TestInfo._(_running);

  /// A fixture `test.extend` set up: `f.get<Workspace>('workspace')`.
  T get<T>(String name) {
    if (!values.containsKey(name)) {
      throw TestError(
        TestErrorCode.invalidArgument,
        'no fixture named "$name"; fixtures are ${values.keys.join(', ')}',
      );
    }
    return values[name] as T;
  }

  Object? operator [](String name) => get<Object?>(name);
}

/// The running test.
final class TestInfo {
  TestInfo._(this._attempt);
  final Attempt _attempt;

  List<String> get titlePath => List.unmodifiable(_attempt.titlePath);
  String get title => _attempt.titlePath.last;
  int get retry => _attempt.retry;
  Duration get timeout => _attempt.timeout;
  List<String> get attachments => List.unmodifiable(_attempt.artifacts.written);
}

/// One fixture being set up for an attempt; [teardown] ends its `use`.
final class ActiveFixture {
  ActiveFixture(this.name, this._release, this._done);
  final String name;
  final Completer<void> _release;
  final Future<void> _done;

  Future<void> teardown() {
    if (!_release.isCompleted) _release.complete();
    return _done;
  }
}

/// Sets up [fixture] under [name] into [fixtures]; returns once `use` got its value.
Future<ActiveFixture> setUpFixture(String name, Fixture<Object?> fixture, Fixtures fixtures) async {
  final ready = Completer<void>();
  final release = Completer<void>();
  Future<void> use(Object? value) {
    fixtures.values[name] = value;
    if (!ready.isCompleted) ready.complete();
    return release.future;
  }

  final done = Future<void>.sync(() => fixture.fn(fixtures, use)).then(
    (_) {
      if (!ready.isCompleted) {
        ready.completeError(TestError(TestErrorCode.collectionError, 'fixture "$name" returned without calling use()'));
      }
    },
    onError: (Object error, StackTrace stack) {
      if (!ready.isCompleted) {
        ready.completeError(error, stack);
      } else {
        Error.throwWithStackTrace(error, stack);
      }
    },
  );
  await ready.future;
  return ActiveFixture(name, release, done);
}
