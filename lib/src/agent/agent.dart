/// The agent: goals (`act`) and judgments (`assertThat`, `waitFor`,
/// `extract`) inside a flutter_test `testWidgets`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../cache/recorder.dart';
import '../cache/store.dart';
import '../engine/flutter_engine.dart';
import '../config.dart';
import '../engine/node.dart';
import '../errors.dart';
import 'scroll.dart' show pollDelay;
import '../runner/attempt.dart';
import '../schema.dart';
import '../secrets.dart';
import 'models/model.dart';
import 'observation.dart';
import 'prompts.dart';
import 'step.dart';
import 'tool.dart';

export 'step.dart' show ActionEvent, ActionHook, BeforeActionEvent, BeforeActionHook;

/// What one passing `act` step did.
final class ActResult {
  const ActResult({required this.summary, required this.modelCalls, required this.actions, this.cache});

  /// The agent's one-line account of the step, or the replay's.
  final String summary;

  /// How the replay cache took part; null when caching is off.
  final StepCacheInfo? cache;

  /// Model calls the step spent; 0 when a cached replay finished it.
  final int modelCalls;

  /// Actions the step performed.
  final int actions;

  @override
  String toString() => summary;
}

/// What a judgment is shown: the tree (`false`), the tree and a screenshot
/// (`true`), or the screenshot alone (`'only'`).
typedef VisionMode = Object;

/// An LLM agent that drives the app a [WidgetTester] pumped: the npm
/// package's `agent` fixture, bound to one `testWidgets` body.
///
/// ```dart
/// testWidgets('adds a todo', (tester) async {
///   await tester.pumpWidget(const TodoApp());
///   final agent = Agent(tester, e2e);
///   await agent.act('add the todo "Buy milk"');
///   expect(find.text('Buy milk'), findsOneWidget);
/// });
/// ```
///
/// [name] picks the `agents` entry (`default` unless set); [context] adds
/// test-specific context to the entry's. A call without a configured model
/// is `MODEL_UNAVAILABLE`.
final class Agent {
  factory Agent(WidgetTester tester, E2EConfig config, {String name = 'default', String? context}) {
    config.validate();
    installSecretVault(SecretVault(secrets: config.secrets, credentials: config.credentials));
    final engine = FlutterEngine(tester, bundleId: config.identity);
    final attempt = Attempt(
      engine: engine,
      config: config,
      titlePath: [tester.testDescription],
      cache: _cacheSession(config, engine.platform),
    );
    registerAttempt(attempt);
    addTearDown(engine.dispose);
    return Agent._(attempt, config, name, context);
  }

  Agent._(this._attempt, this._config, this.name, this._extraContext);

  final Attempt _attempt;
  final E2EConfig _config;
  final String? _extraContext;

  /// The `agents` entry this agent runs with.
  final String name;

  /// The steps this agent took, as the report records them.
  List<StepRecord> get steps => List.unmodifiable(_attempt.steps);

  /// The screen as the agent reads it: one node per line, secrets redacted.
  Future<String> tree() async {
    final observation = await _attempt.engine.observe();
    return renderObservation(observation, _attempt.vault, maxBytes: 1 << 20).text;
  }

  static CacheStore? _defaultStore;

  static CacheSession _cacheSession(E2EConfig config, String platform) {
    if (config.cacheMode == CacheMode.off) return CacheSession.off();
    final store = config.cache.store ?? (_defaultStore ??= defaultCacheStore());
    return CacheSession(
      store: store,
      mode: config.cacheMode,
      strict: config.cache.strict || const bool.fromEnvironment('E2E_STRICT_CACHE'),
      identity: '${config.identity ?? 'app'}|$platform',
    );
  }

  /// Summaries of the act steps that passed in this attempt.
  final List<String> _ledger = [];

  AgentConfig _entry(String? override) {
    final key = override ?? name;
    final entry = _config.agents[key];
    if (entry == null) {
      throw AgentError(
        AgentErrorCode.modelUnavailable,
        _config.agents.isEmpty
            ? 'no agent is configured: add agents: {"default": AgentConfig(model: ...)} to the config'
            : 'no agent named "$key"; agents are ${_config.agents.keys.join(', ')}',
      );
    }
    return entry;
  }

  LanguageModel _model(AgentConfig entry, {required bool judge}) {
    final model = judge ? (entry.judge ?? entry.model) : entry.model;
    if (model == null) {
      throw AgentError(AgentErrorCode.modelUnavailable, 'agent "$name" has no model: set AgentConfig(model: ...)');
    }
    return model;
  }

  String? _context(AgentConfig entry) {
    final parts = [?entry.context, ?_extraContext].where((c) => c.trim().isNotEmpty).toList();
    return parts.isEmpty ? null : parts.join('\n\n');
  }

  static Map<String, Object?>? _shownParams(Map<String, Object?>? params) {
    if (params == null) return null;
    Object? show(Object? value) => switch (value) {
      Unique(:final value) => value,
      Secret(:final name, :final purpose) => {'secret': name, 'purpose': purpose.label, 'fill': 'type_secret'},
      Map() => {for (final e in value.entries) '${e.key}': show(e.value)},
      List() => value.map(show).toList(),
      _ => value,
    };
    final shown = show(params) as Map<String, Object?>;
    final size = utf8.encode(jsonEncode(shown)).length;
    if (size > 65536) throw TestError(TestErrorCode.invalidArgument, 'params are at most 64 KiB');
    return shown;
  }

  // ------------------------------------------------------------------- act

  /// Plans and performs the actions one goal needs; resolves with what the
  /// step did, throws an [AgentError] when the goal fails or is blocked.
  ///
  /// Supply [verify] to check the app state or evidence collected by
  /// [onBeforeAction] and [onAction]. The callback runs once after a passing
  /// model or executor verdict, or after a complete replay, before the step
  /// can pass or update the cache. Use it to inspect the step's effects.
  /// Returning false throws `ASSERTION_FAILED` for a live verdict or
  /// `REPLAY_STALE` for a complete replay, with no model fallback. Exceptions
  /// from [verify] propagate. Verification uses the remaining step timeout.
  /// A callback already running may continue after the timeout. Actions
  /// already performed stay applied.
  Future<ActResult> act(
    String instruction, {
    Map<String, Object?>? params,
    Duration? timeout,
    int? maxSteps,
    int? maxModelCalls,
    ActionHook? onAction,
    BeforeActionHook? onBeforeAction,
    FutureOr<bool> Function()? verify,
    String? agent,
  }) {
    _checkInstruction(instruction, 'agent.act');
    return _attempt.step('agent.act', instruction, (record) async {
      final entry = _entry(agent);
      final steps = _lower(maxSteps, entry.maxSteps, 'maxSteps');
      final calls = _lower(maxModelCalls, entry.maxModelCalls, 'maxModelCalls');
      final session = StepSession(
        attempt: _attempt,
        kind: StepKind.act,
        instruction: instruction,
        deadline: _attempt.engine.now().add(timeout ?? _config.actTimeout),
        maxSteps: steps,
        maxModelCalls: calls,
        maxObservationBytes: entry.maxObservationBytes,
        params: params,
        onAction: onAction,
        onBeforeAction: onBeforeAction,
      );
      _attempt.engine.requireOpen();
      final cache = _attempt.cache;
      final key = cache.keyFor(instruction, params, agent ?? name);
      final start = await session.observe();
      String? handoff;
      StepCacheInfo? info = cache.enabled ? StepCacheInfo(key: key, status: 'miss') : null;
      final entryFound = await cache.lookup(key);
      if (entryFound != null) {
        final replay = await _replay(session, entryFound, start);
        if (replay.complete) {
          if (verify != null) {
            record.data.addAll({'actions': session.actions, 'modelCalls': 0});
            if (!await _verifyAct(session, verify)) {
              throw AgentError(
                AgentErrorCode.replayStale,
                'the completed replay did not satisfy the step verification',
              );
            }
          }
          record.data.addAll({'cache': 'hit', 'actions': session.actions, 'modelCalls': 0});
          _ledger.add('$instruction — ${entryFound.summary}');
          cache.stage(key, entryFound);
          await _commit(quiet: true);
          return ActResult(
            summary: entryFound.summary,
            modelCalls: 0,
            actions: session.actions,
            cache: StepCacheInfo(key: key, status: 'hit', replayedActions: replay.replayed),
          );
        }
        if (cache.strict) {
          throw AgentError(
            AgentErrorCode.replayStale,
            'the recording of "$instruction" no longer replays: ${replay.reason}',
          );
        }
        if (verify == null) cache.markStale(key);
        handoff = replay.notice;
        info = StepCacheInfo(key: key, status: 'partial', replayedActions: replay.replayed, reason: replay.reason);
      }
      session.source = 'model';
      final outcome = entry.executor != null
          ? await _runExecutor(entry.executor!, session, instruction, params)
          : await _runActLoop(entry, session, instruction, params, handoff);
      record.data.addAll({'modelCalls': session.modelCalls, 'actions': session.actions, 'cache': ?info?.status});
      switch (outcome.status) {
        case StepVerdictStatus.passed:
          if (verify != null && !await _verifyAct(session, verify)) {
            throw AgentError(
              AgentErrorCode.assertionFailed,
              'the completed actions did not satisfy the step verification',
              status: StepVerdictStatus.failed,
            );
          }
          if (verify != null && entryFound != null) cache.markStale(key);
          _ledger.add('$instruction — ${outcome.summary}');
          if (session.recordable && session.recorded.isNotEmpty) {
            cache.stage(
              key,
              CachedStep(
                instruction: instruction,
                actions: session.recorded,
                summary: outcome.summary,
                startLocation: start.location,
                endLocation: session.latest?.location,
                recordedAt: _attempt.engine.now().toUtc().toIso8601String(),
              ),
            );
          }
          await _commit();
          return ActResult(
            summary: outcome.summary,
            modelCalls: session.modelCalls,
            actions: session.actions,
            cache: info == null
                ? null
                : StepCacheInfo(
                    key: key,
                    status: info.status == 'miss' ? 'recorded' : info.status,
                    replayedActions: info.replayedActions,
                    reason: info.reason,
                  ),
          );
        case StepVerdictStatus.failed:
        case StepVerdictStatus.blocked:
          throw AgentError(
            outcome.errorCode ??
                (outcome.status == StepVerdictStatus.failed
                    ? AgentErrorCode.assertionFailed
                    : AgentErrorCode.testSetupFailed),
            _attempt.vault.redact(outcome.summary),
            status: outcome.status,
            details: outcome.transcript,
          );
      }
    });
  }

  Future<bool> _verifyAct(StepSession session, FutureOr<bool> Function() verify) async {
    Never timedOut() => throw AgentError(AgentErrorCode.stepTimeout, 'the step timed out during verification');

    final remaining = session.remaining;
    if (remaining == Duration.zero) timedOut();
    final verified = await Future<bool>.sync(verify).timeout(remaining, onTimeout: timedOut);
    if (session.timedOut) timedOut();
    return verified;
  }

  /// Writes what a passing step recorded, or the stale entry it replaced.
  Future<void> _commit({bool quiet = false}) async {
    final written = await _attempt.engine.runAsync(_attempt.cache.commit);
    if (written > 0 && !quiet) debugPrint('[e2e] cache: recorded $written step(s)');
  }

  Future<LoopOutcome> _runActLoop(
    AgentConfig entry,
    StepSession session,
    String instruction,
    Map<String, Object?>? params,
    String? handoff,
  ) async {
    final model = _model(entry, judge: false);
    var observation = session.latest ?? await session.observe();
    if (interactiveNodeCount(observation) == 0) {
      session.pixelsMode = true;
      observation = await session.observe(pixels: true);
    }
    final secrets = session.secrets;
    final title = testTitleLine(_attempt.titlePath);
    final opening = [
      ?title,
      'Execute this test step: $instruction',
      if (params != null) 'Step parameters:\n${jsonEncode(_shownParams(params))}',
      if (secrets.isNotEmpty)
        'Secrets to fill with type_secret, by name: ${secrets.map((s) => '"${s.name}" (${s.purpose.label})').join(', ')}.',
      ?handoff,
      if (_ledger.isNotEmpty)
        'Previously completed steps:\n${[for (final (i, s) in _ledger.indexed) '${i + 1}. ${_cut(s, 500)}'].join('\n')}',
      session.presenter.open(observation),
    ].join('\n\n');
    final context = _context(entry);
    final system = [
      baseRules,
      verdictRules,
      toolCallsOnlyRule,
      sameTurnVerdictRule,
      if (entry.system != null && entry.system!.trim().isNotEmpty) entry.system!,
      if (context != null) '<project-context>\n$context\n</project-context>',
    ].join('\n\n');
    return session.runLoop(
      model: model,
      system: system,
      opening: opening,
      openingPixels: observation.pixels,
      tools: session.tools(entry.tools, readOnly: false),
      providerOptions: entry.providerOptions,
    );
  }

  Future<LoopOutcome> _runExecutor(
    StepExecutor executor,
    StepSession session,
    String instruction,
    Map<String, Object?>? params,
  ) async {
    final verdict = await executor.runStep(
      _ExecutorContext(
        session,
        ExecutorStep(kind: StepKind.act, instruction: instruction, params: _shownParams(params)),
        _attempt,
      ),
    );
    return LoopOutcome(status: verdict.status, summary: verdict.summary, errorCode: verdict.errorCode, transcript: '');
  }

  // ---------------------------------------------------------------- replay

  Future<_Replay> _replay(StepSession session, CachedStep entry, Observation start) async {
    if (entry.startLocation != null && start.location != null && entry.startLocation != start.location) {
      return _Replay.stopped(
        0,
        entry,
        'start-mismatch',
        'the app is on ${start.location}, the recording started on ${entry.startLocation}',
      );
    }
    session.source = 'replay';
    var replayed = 0;
    final summaries = <String>[];
    for (final action in entry.actions) {
      final observation = await session.observe();
      SemanticNode? target;
      if (action.target != null) {
        // A control that is still loading gets a short wait before the replay gives up.
        target = action.target!.locate(observation.root);
        for (var tries = 0; target == null && tries < 4; tries++) {
          await session.engine.wait(pollDelay(tries));
          target = action.target!.locate((await session.observe()).root);
        }
        if (target == null) {
          return _Replay.stopped(
            replayed,
            entry,
            'target-missing',
            'the recorded target ${action.target} is not on screen',
            summaries,
          );
        }
      }
      final output = await _perform(session, action, target);
      if (output.text.startsWith('Failed') || output.text.startsWith('Refused')) {
        return _Replay.stopped(replayed, entry, 'action-failed', output.text.split('\n').first, summaries);
      }
      replayed += 1;
      summaries.add(action.summary);
    }
    final end = session.latest ?? await session.observe();
    if (entry.endLocation != null && end.location != null && entry.endLocation != end.location) {
      return _Replay.stopped(
        replayed,
        entry,
        'end-mismatch',
        'the replay ended on ${end.location}, the recording on ${entry.endLocation}',
        summaries,
      );
    }
    return _Replay(complete: true, replayed: replayed);
  }

  Future<ToolOutput> _perform(StepSession session, RecordedAction action, SemanticNode? target) {
    final params = session.params;
    final id = target?.id;
    switch (action.name) {
      case 'tap':
        return session.tap(id!);
      case 'doubleTap':
        return session.doubleTap(id!);
      case 'longPress':
        return session.longPress(id!);
      case 'type':
        return session.type(id, fillSlots(action.value ?? '', params));
      case 'typeFocused':
        return session.type(null, fillSlots(action.value ?? '', params), replace: action.checked == true);
      case 'typeSecret':
        return session.typeSecret(id!, action.secret!);
      case 'press':
        return session.press(id, action.key!, int.tryParse(action.value ?? '') ?? 1);
      case 'check':
        return session.check(id!, action.checked ?? true);
      case 'scroll':
        return session.scroll(action.direction ?? 'down', id, int.tryParse(action.value ?? '') ?? 1);
      case 'scrollTo':
        return session.scrollTo(id: id);
      case 'scrollUntil':
        return session.scrollTo(text: action.value, direction: action.direction ?? 'down');
      case 'back':
        return session.back();
      case 'dismissKeyboard':
        return session.dismissKeyboard();
    }
    return Future.value(ToolOutput('Failed: unknown recorded action ${action.name}'));
  }

  // ------------------------------------------------------------- judgments

  /// Judges a natural-language assertion against the current screen.
  /// (`agent.assert` in the npm package; `assert` is reserved in Dart.)
  Future<void> assertThat(
    String assertion, {
    VisionMode vision = false,
    bool explore = false,
    int? maxSteps,
    int? maxModelCalls,
    Map<String, Object?>? params,
    Duration? timeout,
    bool screenshot = true,
    String? agent,
  }) {
    _checkInstruction(assertion, 'agent.assertThat');
    _checkVision(vision);
    if (!explore && (maxSteps != null || maxModelCalls != null)) {
      throw TestError(TestErrorCode.invalidArgument, 'maxSteps and maxModelCalls require explore: true');
    }
    return _attempt.step('agent.assert', assertion, (record) async {
      final entry = _entry(agent);
      final deadline = _attempt.engine.now().add(_attempt.bounded(timeout ?? entry.judgmentTimeout));
      final session = StepSession(
        attempt: _attempt,
        kind: StepKind.assertion,
        instruction: assertion,
        deadline: deadline,
        maxSteps: _lower(maxSteps, 10, 'maxSteps'),
        maxModelCalls: _lower(maxModelCalls, explore ? 6 : 2, 'maxModelCalls'),
        maxObservationBytes: entry.maxObservationBytes,
        params: params,
      );
      _attempt.engine.requireOpen();
      if (explore) {
        final outcome = await _explore(entry, session, assertion, params, vision);
        record.data['modelCalls'] = session.modelCalls;
        if (outcome.status != StepVerdictStatus.passed) {
          throw AgentError(
            outcome.errorCode ?? AgentErrorCode.assertionFailed,
            _attempt.vault.redact(outcome.summary),
            status: StepVerdictStatus.failed,
            details: outcome.transcript,
          );
        }
        return;
      }
      final judgment = await _judge(entry, session, assertion, params, vision);
      record.data['modelCalls'] = session.modelCalls;
      if (screenshot && judgment.verdict != 'holds') await _evidence(assertion);
      switch (judgment.verdict) {
        case 'holds':
          return;
        case 'fails':
          throw AgentError(AgentErrorCode.assertionFailed, judgment.explanation, status: StepVerdictStatus.failed);
        default:
          throw AgentError(
            AgentErrorCode.assertionInconclusive,
            judgment.explanation,
            status: StepVerdictStatus.failed,
          );
      }
    });
  }

  /// Waits until a natural-language condition holds. It calls the model only
  /// when the screen or its location changes, at most once per [interval]
  /// while it keeps changing.
  Future<void> waitFor(
    String condition, {
    VisionMode vision = false,
    Map<String, Object?>? params,
    Duration? timeout,
    Duration interval = const Duration(seconds: 3),
    int? maxModelCalls,
    String? agent,
  }) {
    _checkInstruction(condition, 'agent.waitFor');
    _checkVision(vision);
    if (interval < const Duration(milliseconds: 100) || interval > const Duration(seconds: 60)) {
      throw TestError(TestErrorCode.invalidArgument, 'interval is 100 ms through 60 s');
    }
    return _attempt.step('agent.waitFor', condition, (record) async {
      final entry = _entry(agent);
      final engine = _attempt.engine;
      final session = StepSession(
        attempt: _attempt,
        kind: StepKind.waitFor,
        instruction: condition,
        deadline: engine.now().add(_attempt.bounded(timeout ?? entry.judgmentTimeout)),
        maxSteps: 1,
        maxModelCalls: _lower(maxModelCalls, entry.maxModelCalls, 'maxModelCalls'),
        maxObservationBytes: entry.maxObservationBytes,
        params: params,
      );
      engine.requireOpen();
      String? judgedRevision;
      DateTime? judgedAt;
      var lastExplanation = 'no judgment yet';
      var tries = 0;
      while (true) {
        final observation = await engine.observe();
        final key = '${observation.revision}|${observation.location}';
        final due = judgedAt == null || engine.now().difference(judgedAt) >= interval;
        if (key != judgedRevision && due) {
          if (session.modelCalls >= session.maxModelCalls) {
            throw AgentError(
              AgentErrorCode.stepBudgetExhausted,
              'waitFor exhausted its model-call budget; last judgment: $lastExplanation',
            );
          }
          final _Judgment judgment;
          try {
            judgment = await _judge(entry, session, condition, params, vision, observation: observation);
          } on AgentError catch (error) {
            if (error.code == AgentErrorCode.stepTimeout) {
              throw AgentError(AgentErrorCode.stepTimeout, 'waitFor timed out; last judgment: $lastExplanation');
            }
            rethrow;
          }
          record.data['modelCalls'] = session.modelCalls;
          if (judgment.verdict == 'holds') return;
          lastExplanation = judgment.explanation;
          judgedRevision = key;
          judgedAt = engine.now();
          tries = 0;
        }
        if (session.timedOut) {
          throw AgentError(AgentErrorCode.stepTimeout, 'waitFor timed out; last judgment: $lastExplanation');
        }
        await engine.wait(pollDelay(tries++));
      }
    });
  }

  /// Reads data from the screen into [schema]'s type, with one repair round.
  Future<T> extract<T>(
    String instruction, {
    required Schema<T> schema,
    VisionMode vision = false,
    Duration? timeout,
    String? agent,
  }) {
    _checkInstruction(instruction, 'agent.extract');
    _checkVision(vision);
    return _attempt.step('agent.extract', instruction, (record) async {
      final entry = _entry(agent);
      final session = StepSession(
        attempt: _attempt,
        kind: StepKind.extract,
        instruction: instruction,
        deadline: _attempt.engine.now().add(_attempt.bounded(timeout ?? entry.judgmentTimeout)),
        maxSteps: 1,
        maxModelCalls: 2,
        maxObservationBytes: entry.maxObservationBytes,
      );
      _attempt.engine.requireOpen();
      final model = _model(entry, judge: true);
      final observation = await _attempt.engine.observe(pixels: vision != false);
      _requirePixels(vision, observation);
      final responseSchema = {
        'type': 'object',
        'properties': {
          'found': {'type': 'boolean'},
          'value': schema.toJsonSchema(),
          'missing': {
            'type': ['string', 'null'],
          },
        },
        'required': ['found', 'value', 'missing'],
      };
      String? repair;
      String? lastRaw;
      for (var round = 0; round < 2; round++) {
        final prompt = _prompt(
          request: '$extractRequest\nResponse schema of "value": ${jsonEncode(schema.toJsonSchema())}',
          instruction: instruction,
          observation: observation,
          vision: vision,
          repair: repair == null ? null : _repairBlock(lastRaw, repair, outlet: extractRepairOutlet),
        );
        final response = await session.callModel(
          model,
          ModelRequest(
            system: buildSystem('extract', _context(entry)),
            messages: [_userMessage(prompt, observation, vision)],
            jsonResponse: true,
            responseSchema: responseSchema,
            providerOptions: entry.providerOptions,
          ),
        );
        record.data['modelCalls'] = session.modelCalls;
        lastRaw = response.text;
        final json = _parseJson(response.text);
        if (json == null || json['found'] is! bool) {
          repair = 'the response is not a JSON object with "found", "value", and "missing"';
          continue;
        }
        if (json['found'] == false) {
          throw AgentError(
            AgentErrorCode.assertionInconclusive,
            'nothing to extract: ${json['missing'] ?? 'the data is not on screen'}',
            status: StepVerdictStatus.failed,
          );
        }
        switch (schema.validate(json['value'])) {
          case SchemaSuccess(:final value):
            return value;
          case SchemaFailure(:final issues):
            repair = issues
                .map((i) => i.path.isEmpty ? i.message : 'value.${i.path.join('.')}: ${i.message}')
                .join('; ');
        }
      }
      throw AgentError(
        AgentErrorCode.modelOutputInvalid,
        'the extraction did not match the schema: $repair',
        status: StepVerdictStatus.failed,
      );
    });
  }

  Future<_Judgment> _judge(
    AgentConfig entry,
    StepSession session,
    String instruction,
    Map<String, Object?>? params,
    VisionMode vision, {
    Observation? observation,
  }) async {
    final model = _model(entry, judge: true);
    final screen = observation != null && (vision == false || observation.pixels != null)
        ? observation
        : await _attempt.engine.observe(pixels: vision != false);
    _requirePixels(vision, screen);
    String? repair;
    String? lastRaw;
    for (var round = 0; round < 2; round++) {
      final prompt = _prompt(
        request: judgmentRequest,
        instruction: instruction,
        params: _shownParams(params),
        observation: screen,
        vision: vision,
        repair: repair == null ? null : _repairBlock(lastRaw, repair),
      );
      final response = await session.callModel(
        model,
        ModelRequest(
          system: buildSystem('judgment', _context(entry)),
          messages: [_userMessage(prompt, screen, vision)],
          jsonResponse: true,
          providerOptions: entry.providerOptions,
        ),
      );
      lastRaw = response.text;
      final json = _parseJson(response.text);
      final verdict = json?['verdict'];
      final explanation = json?['explanation'];
      if (verdict is String && const {'holds', 'fails', 'inconclusive'}.contains(verdict) && explanation is String) {
        return _Judgment(verdict, _attempt.vault.redact(explanation));
      }
      repair =
          'the response must be {"protocolVersion": "agent-judgment-2", "explanation": string, "verdict": "holds" | "fails" | "inconclusive"}';
    }
    throw AgentError(
      AgentErrorCode.modelOutputInvalid,
      'the judge did not answer in the judgment protocol',
      status: StepVerdictStatus.failed,
    );
  }

  Future<LoopOutcome> _explore(
    AgentConfig entry,
    StepSession session,
    String assertion,
    Map<String, Object?>? params,
    VisionMode vision,
  ) async {
    final model = entry.model ?? _model(entry, judge: true);
    session.pixelsMode = vision != false;
    final observation = await session.observe(pixels: vision != false);
    _requirePixels(vision, observation);
    final title = testTitleLine(_attempt.titlePath);
    final opening = [
      ?title,
      'Judge whether this assertion holds: $assertion',
      if (params != null) 'Step parameters:\n${jsonEncode(_shownParams(params))}',
      vision == 'only' ? 'Judge from the screenshots only.' : session.presenter.open(observation),
    ].join('\n\n');
    final context = _context(entry);
    final tools = session.tools(entry.tools, readOnly: true);
    if (vision == false) tools.remove('screenshot');
    return session.runLoop(
      model: model,
      system: [
        assertRules,
        verdictRules,
        toolCallsOnlyRule,
        if (context != null) '<project-context>\n$context\n</project-context>',
      ].join('\n\n'),
      opening: opening,
      openingPixels: observation.pixels,
      tools: tools,
      providerOptions: entry.providerOptions,
    );
  }

  String _prompt({
    required String request,
    required String instruction,
    Map<String, Object?>? params,
    required Observation observation,
    required VisionMode vision,
    String? repair,
  }) {
    final title = testTitleLine(_attempt.titlePath);
    final sections = <String>[
      request,
      '',
      if (title != null) ...[title, ''],
      '<instruction>',
      instruction,
      if (params != null) 'Parameters: ${jsonEncode(params)}',
      '</instruction>',
    ];
    if (vision != 'only') {
      final rendered = renderObservation(observation, _attempt.vault);
      final location = observation.location == null ? '' : ' location=${jsonEncode(observation.location)}';
      sections.addAll([
        '',
        '<observation revision="${observation.revision}"$location viewport="${observation.viewport.width.round()}x${observation.viewport.height.round()}">',
        rendered.text,
        '</observation>',
        if (rendered.truncated) 'The observation above is incomplete: nodes past its cut are on screen but not listed.',
      ]);
    }
    final pixels = observation.pixels;
    if (pixels != null && vision != false) {
      sections.addAll([
        '',
        'A screenshot of the current screen is attached, ${pixels.width}x${pixels.height} pixels.',
        if (vision == 'only') ...[
          'It is the only evidence in this request: no accessibility tree is attached, on purpose.',
          'Answer from what the screenshot shows, and say so when it does not show enough.',
          'Its observation revision is "${observation.revision}".',
        ] else
          'Its pixels are the logical pixels the node geometry above uses.',
      ]);
    }
    if (repair != null) sections.addAll(['', repair]);
    return sections.join('\n');
  }

  static String _repairBlock(String? raw, String issue, {String? outlet}) => [
    '<previous-attempt-rejected>',
    'Your previous response was rejected. Do not repeat it.',
    if (raw != null) 'previous response: ${_cut(raw, 2000)}',
    'validation errors: $issue',
    'Return a corrected response that satisfies every error above.',
    ?outlet,
    '</previous-attempt-rejected>',
  ].join('\n');

  static ModelMessage _userMessage(String prompt, Observation observation, VisionMode vision) => ModelMessage(
    MessageRole.user,
    [TextPart(prompt), if (vision != false && observation.pixels != null) ImagePart(observation.pixels!.png)],
  );

  void _requirePixels(VisionMode vision, Observation observation) {
    if (vision == 'only' && observation.pixels == null) {
      throw AgentError(
        AgentErrorCode.policyDenied,
        "vision: 'only' requires a screenshot, and the screen could not be captured",
      );
    }
  }

  Future<void> _evidence(String label) async {
    try {
      final pixels = await _attempt.engine.screenshot();
      if (pixels != null) await _attempt.artifacts.saveScreenshot(label, pixels);
    } on Object {
      // Evidence is best effort; the verdict stands.
    }
  }

  static Map<String, Object?>? _parseJson(String text) {
    var body = text.trim();
    final fence = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$').firstMatch(body);
    if (fence != null) body = fence.group(1)!;
    final start = body.indexOf('{');
    final end = body.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(body.substring(start, end + 1));
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }

  static void _checkInstruction(String instruction, String api) {
    if (instruction.trim().isEmpty) throw TestError(TestErrorCode.invalidArgument, '$api needs an instruction');
  }

  static void _checkVision(VisionMode vision) {
    if (vision != true && vision != false && vision != 'only') {
      throw TestError(TestErrorCode.invalidArgument, "vision is true, false, or 'only'");
    }
  }

  static int _lower(int? requested, int ceiling, String name) {
    if (requested == null) return ceiling;
    if (requested < 1) throw TestError(TestErrorCode.invalidArgument, '$name must be at least 1');
    return requested < ceiling ? requested : ceiling;
  }

  static String _cut(String text, int max) => text.length > max ? '${text.substring(0, max)}…' : text;
}

final class _Judgment {
  const _Judgment(this.verdict, this.explanation);
  final String verdict;
  final String explanation;
}

final class _Replay {
  const _Replay({required this.complete, required this.replayed, this.reason, this.notice});

  factory _Replay.stopped(
    int replayed,
    CachedStep entry,
    String reason,
    String detail, [
    List<String> summaries = const [],
  ]) {
    final lines = [
      'Cached replay already performed these recorded actions for this step:',
      for (final (i, s) in summaries.indexed) '${i + 1}. $s',
      'Replay stopped ($reason: $detail) after $replayed of ${entry.actions.length} recorded actions.',
      if (reason == 'end-mismatch')
        'Every recorded action ran, but the screen does not show the recorded end state. Check whether the step actually took effect before doing anything — the recorded flow may have silently failed to commit.',
      'Continue the step from the CURRENT screen state shown below — do NOT redo the actions above.',
    ];
    return _Replay(
      complete: false,
      replayed: replayed,
      reason: reason,
      notice: replayed == 0 && reason != 'end-mismatch' ? null : lines.join('\n'),
    );
  }

  final bool complete;
  final int replayed;
  final String? reason;
  final String? notice;
}

final class _ExecutorContext implements StepExecutorContext {
  _ExecutorContext(this.session, this.step, this.attempt);
  final StepSession session;
  @override
  final ExecutorStep step;
  final Attempt attempt;

  @override
  String get platform => session.engine.platform;
  @override
  List<String> get titlePath => attempt.titlePath;
  @override
  Future<Observation> observe({bool pixels = false}) => session.observe(pixels: pixels);
  @override
  String render(Observation observation) => renderObservation(observation, session.vault).text;
  @override
  ExecutorActions get actions => _Actions(session);
}

final class _Actions implements ExecutorActions {
  _Actions(this.session);
  final StepSession session;

  Future<void> _check(Future<ToolOutput> output) async {
    final result = await output;
    if (result.text.startsWith('Failed') || result.text.startsWith('Refused')) {
      throw AgentError(AgentErrorCode.actionFailed, result.text.split('\n').first);
    }
  }

  @override
  Future<void> tap(String id) => _check(session.tap(id));
  @override
  Future<void> doubleTap(String id) => _check(session.doubleTap(id));
  @override
  Future<void> longPress(String id) => _check(session.longPress(id));
  @override
  Future<void> type(String id, String value) => _check(session.type(id, value));
  @override
  Future<void> press(String key, {String? id}) => _check(session.press(id, key, 1));
  @override
  Future<void> scroll(String direction, {String? id}) => _check(session.scroll(direction, id, 1));
  @override
  Future<void> scrollTo(String id) => _check(session.scrollTo(id: id));
  @override
  Future<void> check(String id, {bool checked = true}) => _check(session.check(id, checked));
  @override
  Future<void> back() => _check(session.back());
  @override
  Future<void> dismissKeyboard() => _check(session.dismissKeyboard());
}
