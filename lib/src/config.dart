/// The agent config: models, the replay cache, secrets, budgets. The port
/// of the `agents`, `cache`, and `secrets` parts of `e2e.config.ts`; the test
/// runner, the app launch, and assertions are flutter_test's own.
library;

import 'agent/models/model.dart';
import 'agent/tool.dart';
import 'cache/store.dart';
import 'errors.dart';
import 'secrets.dart';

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

  /// Where entries live; defaults to `.e2e/cache/entries.json`: read from
  /// the app's assets on a device, where `e2eDriver()` writes new entries
  /// back on the host, and read and written directly in a host `flutter test`.
  final CacheStore? store;

  /// Fail a step whose recording no longer replays with `REPLAY_STALE`
  /// instead of handing it to the agent.
  final bool strict;
}

/// What every [Agent] made from it runs with: the agents by name, the replay
/// cache, and the secrets the model must never see.
///
/// ```dart
/// final e2e = E2EConfig(
///   agents: {'default': AgentConfig(model: google('gemini-3-flash-preview'))},
/// );
/// ```
final class E2EConfig {
  const E2EConfig({
    required this.agents,
    this.cache = const CacheConfig(),
    this.secrets = const {},
    this.credentials = const {},
    this.identity,
    this.actTimeout = const Duration(seconds: 120),
    this.ci,
  });

  /// The agents by name; `default` is the one an [Agent] runs with unless
  /// it names another.
  final Map<String, AgentConfig> agents;
  final CacheConfig cache;

  /// Named values the model must never see: a `String` or a [SecretProvider].
  final Map<String, Object> secrets;

  /// Named accounts; `credentials.user(name).password` is a secret named `<name>.password`.
  final Map<String, CredentialConfig> credentials;

  /// The app's stable identity (bundle id, package name), joined into every
  /// replay-cache key with the platform. Defaults to `app`.
  final String? identity;

  /// Default deadline of one `agent.act` call.
  final Duration actTimeout;

  /// Whether this run is CI; defaults to `--dart-define=CI=true`.
  final bool? ci;

  bool get isCI => ci ?? const bool.fromEnvironment('CI');

  CacheMode get cacheMode => cache.mode ?? (isCI && cache.store == null ? CacheMode.readOnly : CacheMode.readWrite);

  void validate() {
    if (actTimeout <= Duration.zero) throw TestError(TestErrorCode.invalidConfig, 'actTimeout must be positive');
    for (final MapEntry(:key, :value) in agents.entries) {
      value.validate(key);
    }
  }
}
