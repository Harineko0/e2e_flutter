/// The project config: targets, agents, the replay cache, secrets, budgets.
/// The port of `e2e.config.ts` and `defineConfig`.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'agent/models/model.dart';
import 'agent/tool.dart';
import 'cache/store.dart';
import 'engine/flutter_engine.dart';
import 'errors.dart';
import 'runner/registry.dart' show prepareRun;
import 'secrets.dart';

/// The app one target tests. In Flutter the app runs in the test's own
/// process, so the target names how to start it: [builder] or [main].
final class TargetApp {
  const TargetApp({
    this.builder,
    this.main,
    this.clearState,
    this.bundleId,
    this.linkBase,
    this.identity,
    this.environment = 'test',
  });

  /// Builds the app's root widget for every fresh launch: `() => const MyApp()`.
  final Widget Function()? builder;

  /// Or the app's `main`, which calls `runApp`.
  final FutureOr<void> Function()? main;

  /// Clears persisted state for `app.clearState()`: shared preferences,
  /// databases, files the app keeps.
  final FutureOr<void> Function()? clearState;

  /// The app's bundle id or package name: the location prefix and the
  /// replay cache's identity.
  final String? bundleId;

  /// Where `app.open('/path')` opens: a path joins it into a deep link
  /// (`myapp://orders/42`). Without it, a path is pushed as a route.
  final String? linkBase;

  /// Stable identity keying the replay cache; defaults to [bundleId].
  final String? identity;

  /// `test`, `staging`, or `production`; joins the cache identity.
  final String environment;

  AppLauncher get launcher => AppLauncher(builder: builder, main: main, clearState: clearState);
}

/// One target: a named surface on one platform.
final class Target {
  const Target({this.name, this.platform, required this.app});

  /// Label in reports and for `--dart-define=E2E_TARGET=<name>`; defaults to the platform.
  final String? name;

  /// `ios` or `android`; unset, the target runs on both.
  final String? platform;
  final TargetApp app;
}

/// One entry of `agents`: the built-in agent with its options, or a custom
/// brain under [executor].
final class AgentConfig {
  const AgentConfig({
    this.model,
    this.judge,
    this.context,
    this.system,
    this.tools = const {},
    this.maxSteps = 25,
    this.maxModelCalls = 25,
    this.judgmentTimeout = const Duration(seconds: 30),
    this.maxObservationBytes = 262144,
    this.maxInputTokens = 64000,
    this.providerOptions = const {},
    this.executor,
  });

  /// The model for `act` and exploring `assert`; no implicit default.
  final LanguageModel? model;

  /// The model for non-exploring `assert`, `waitFor`, and `extract`; defaults to [model].
  final LanguageModel? judge;

  /// What the app calls things, told to every model call this agent makes.
  final String? context;

  /// How the acting agent should work, appended to the built-in rules. Judges never see it.
  final String? system;

  /// Project tools from `defineTool`, offered beside the built-in toolset.
  final Map<String, AgentTool> tools;

  /// Committed actions per agent call, 1 through 100.
  final int maxSteps;

  /// Model requests per agent call, 1 through 100.
  final int maxModelCalls;

  /// Deadline of one `assert`, `waitFor`, or `extract` call.
  final Duration judgmentTimeout;

  /// Observation payload ceiling.
  final int maxObservationBytes;

  /// Input tokens per model request; a dense screen is cut to fit under it.
  final int maxInputTokens;

  /// Provider options every model call carries, keyed by provider.
  final Map<String, Map<String, Object?>> providerOptions;

  /// A custom brain `agent.act()` dispatches to instead of the built-in agent.
  final StepExecutor? executor;

  void validate(String name) {
    if (maxSteps < 1 || maxSteps > 100) {
      throw TestError(TestErrorCode.invalidConfig, 'agents.$name.maxSteps must be 1 through 100');
    }
    if (maxModelCalls < 1 || maxModelCalls > 100) {
      throw TestError(TestErrorCode.invalidConfig, 'agents.$name.maxModelCalls must be 1 through 100');
    }
    if (context != null && context!.length > 16384) {
      throw TestError(TestErrorCode.invalidConfig, 'agents.$name.context is at most 16384 bytes');
    }
    if (executor != null && (system != null || tools.isNotEmpty)) {
      throw TestError(
        TestErrorCode.invalidConfig,
        'agents.$name: system and tools belong to the built-in agent, not an executor',
      );
    }
  }
}

/// Replay cache posture.
enum CacheMode { off, readOnly, readWrite }

final class CacheConfig {
  const CacheConfig({this.mode, this.store, this.strict = false});

  /// Default `readWrite`; `readOnly` in CI when unset.
  final CacheMode? mode;

  /// Where entries live; defaults to a store under the app's temporary
  /// directory that `e2eDriver()` mirrors to `.e2e/cache/` on the host.
  final CacheStore? store;

  /// Fail a step whose recording no longer replays with `REPLAY_STALE`
  /// instead of handing it to the agent.
  final bool strict;
}

/// Which attempts keep a trace.
enum RecordingMode { off, on, retainOnFailure, onFirstRetry, onAllRetries }

/// The config of an e2e suite. See [defineConfig].
final class E2EConfig {
  const E2EConfig({
    required this.targets,
    this.projectId,
    this.timeout = const Duration(seconds: 120),
    this.launchTimeout = const Duration(seconds: 60),
    this.actionTimeout = const Duration(seconds: 30),
    this.assertionTimeout = const Duration(seconds: 5),
    this.cleanupTimeout = const Duration(seconds: 30),
    this.toPassTimeout,
    this.toPassIntervals = const [
      Duration(milliseconds: 100),
      Duration(milliseconds: 250),
      Duration(milliseconds: 500),
      Duration(seconds: 1),
    ],
    this.retries,
    this.agents = const {},
    this.cache = const CacheConfig(),
    this.secrets = const {},
    this.credentials = const {},
    this.trace = RecordingMode.retainOnFailure,
    this.ci,
  });

  /// The surfaces tests run on; at least one.
  final List<Target> targets;
  final String? projectId;

  /// Test attempt deadline.
  final Duration timeout;

  /// App launch budget.
  final Duration launchTimeout;

  /// Budget of every engine operation.
  final Duration actionTimeout;

  /// Default `expect` deadline.
  final Duration assertionTimeout;

  /// Budget of each `afterEach` hook and fixture teardown.
  final Duration cleanupTimeout;

  /// Default timeout of `expect(fn).toPass()`; none by default.
  final Duration? toPassTimeout;
  final List<Duration> toPassIntervals;

  /// Retries per test, 0 through 10; default 1 in CI, else 0.
  final int? retries;

  /// The agents by name; `default` is the one tests run with.
  final Map<String, AgentConfig> agents;
  final CacheConfig cache;

  /// Named values the model must never see: a `String` or a [SecretProvider].
  final Map<String, Object> secrets;

  /// Named accounts; `credentials.user(name).password` is a secret named `<name>.password`.
  final Map<String, CredentialConfig> credentials;
  final RecordingMode trace;

  /// Whether this run is CI; defaults to `--dart-define=CI=true`.
  final bool? ci;

  bool get isCI => ci ?? const bool.fromEnvironment('CI');

  int get resolvedRetries => retries ?? (isCI ? 1 : 0);

  CacheMode get cacheMode => cache.mode ?? (isCI && cache.store == null ? CacheMode.readOnly : CacheMode.readWrite);

  void validate() {
    if (targets.isEmpty) throw TestError(TestErrorCode.invalidConfig, 'targets needs at least one target');
    if (resolvedRetries < 0 || resolvedRetries > 10) {
      throw TestError(TestErrorCode.invalidConfig, 'retries must be 0 through 10');
    }
    for (final target in targets) {
      if (target.app.builder == null && target.app.main == null) {
        throw TestError(
          TestErrorCode.invalidConfig,
          'target ${target.name ?? target.platform ?? ''} app needs builder or main',
        );
      }
      final platform = target.platform;
      if (platform != null && platform != 'ios' && platform != 'android') {
        throw TestError(TestErrorCode.invalidConfig, 'target platform is "ios" or "android", got "$platform"');
      }
    }
    for (final MapEntry(:key, :value) in agents.entries) {
      value.validate(key);
    }
  }

  /// The target this run uses: the one named by `--dart-define=E2E_TARGET`,
  /// else the first whose platform is this device's.
  Target selectTarget(String platform) {
    const named = String.fromEnvironment('E2E_TARGET');
    if (named.isNotEmpty) {
      return targets.firstWhere(
        (t) => (t.name ?? t.platform) == named,
        orElse: () => throw TestError(TestErrorCode.invalidConfig, 'no target named "$named"'),
      );
    }
    return targets.firstWhere(
      (t) => t.platform == null || t.platform == platform,
      orElse: () => throw TestError(TestErrorCode.invalidConfig, 'no target runs on $platform'),
    );
  }
}

/// Returns [config] after validating it, as `defineConfig` does.
E2EConfig defineConfig(E2EConfig config) {
  config.validate();
  return config;
}

E2EConfig? _active;

/// Makes [config] the one every test registered after this call runs with.
/// Call it first in `main()` of each test file.
void useConfig(E2EConfig config) {
  config.validate();
  _active = config;
  prepareRun();
  installSecretVault(SecretVault(secrets: config.secrets, credentials: config.credentials));
}

/// The config in use.
E2EConfig get activeConfig {
  final config = _active;
  if (config == null) {
    throw TestError(TestErrorCode.invalidConfig, 'no config: call useConfig(defineConfig(...)) at the top of main()');
  }
  return config;
}

bool get hasActiveConfig => _active != null;
