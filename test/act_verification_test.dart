import 'dart:async';
import 'dart:convert';

import 'package:e2e_flutter/e2e_flutter.dart';
// Flutter 3.35 does not have package:material_ui.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/scripted_model.dart';

const _goal = 'Open sign-in via the header button';
const _destination = 'Sign-in screen';
const _header = 'Header sign-in';
const _alternate = 'Alternate sign-in';

void main() {
  testWidgets('legacy act accepts a different control that reaches the same screen', (tester) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    final result = await fixture.agent(model: _tapModel(_alternate)).act(_goal);

    expect(fixture.pressed, [_alternate]);
    expect(find.text(_destination), findsOneWidget);
    expect(result.cache?.status, 'recorded');
    expect(fixture.store.entries, hasLength(1));
  });

  testWidgets('verification rejects a model pass for the wrong control before any cache write', (tester) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    final agent = fixture.agent(model: _tapModel(_alternate));

    await expectLater(() => agent.act(_goal, verify: fixture.verify), throwsA(_error(AgentErrorCode.assertionFailed)));

    expect(fixture.pressed, [_alternate]);
    expect(find.text(_destination), findsOneWidget);
    expect(agent.steps.single.status, 'failed');
    expect(fixture.store.mutations, 0);
  });

  testWidgets('a verified executor records the right control and strict replay verifies it without a model', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    final result = await fixture
        .agent(executor: _TapExecutor())
        .act(
          _goal,
          verify: () async {
            await tester.pumpAndSettle();
            return fixture.verify();
          },
        );
    expect(result.cache?.status, 'recorded');
    expect(fixture.store.mutations, 1);

    await fixture.open();
    var verified = 0;
    final replay = await fixture
        .agent(strict: true)
        .act(
          _goal,
          verify: () {
            verified++;
            return fixture.verify();
          },
        );

    expect(fixture.pressed, [_header]);
    expect(verified, 1);
    expect(replay.cache?.status, 'hit');
    expect(replay.modelCalls, 0);
    expect(fixture.store.mutations, 1);
  });

  for (final strict in [true, false]) {
    testWidgets('a completed wrong legacy replay fails with strict=$strict and never falls back', (tester) async {
      final fixture = _Fixture(tester);
      final model = _tapModel(_alternate);
      await fixture.open();
      await fixture.agent(model: model).act(_goal);

      await fixture.open();
      final agent = fixture.agent(strict: strict, model: model);
      await expectLater(() => agent.act(_goal, verify: fixture.verify), throwsA(_error(AgentErrorCode.replayStale)));

      expect(fixture.pressed, [_alternate]);
      expect(find.text(_destination), findsOneWidget);
      expect(model.requests, hasLength(1));
      expect(agent.steps.single.status, 'failed');
      expect(agent.steps.single.data['cache'], isNot('hit'));
      expect(fixture.store.mutations, 1);
    });
  }

  testWidgets('a subsequent successful step cannot delete a rejected partial replay', (tester) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    await fixture.agent(model: _tapModel(_alternate)).act(_goal);
    final key = fixture.store.entries.keys.single;
    final partial = fixture.store.entries[key] = _withUnavailableAction(fixture.store.entries[key]!);
    await fixture.open();
    final model = ScriptedModel((_, _) => tools([_pass()]));
    final agent = fixture.agent(model: model);

    await expectLater(() => agent.act(_goal, verify: fixture.verify), throwsA(_error(AgentErrorCode.assertionFailed)));
    await agent.act('Confirm the screen');

    expect(fixture.pressed, [_alternate]);
    expect(model.requests, hasLength(2));
    expect(fixture.store.entries, {key: partial});
    expect(fixture.store.mutations, 1);
  });

  testWidgets('a verified partial replay replaces the stale recording', (tester) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    await fixture.agent(model: _tapModel(_header)).act(_goal);
    final key = fixture.store.entries.keys.single;
    final original = fixture.store.entries[key]!;
    fixture.store.entries[key] = _withUnavailableAction(original);
    await fixture.open();
    final model = ScriptedModel((_, _) => tools([_pass()]));

    final result = await fixture.agent(model: model).act(_goal, verify: fixture.verify);

    expect(fixture.pressed, [_header]);
    expect(result.cache?.status, 'partial');
    expect(result.cache?.replayedActions, 1);
    expect(model.requests, hasLength(1));
    expect(fixture.store.mutations, 2);
    expect((jsonDecode(fixture.store.entries[key]!) as Map)['actions'], (jsonDecode(original) as Map)['actions']);
  });

  testWidgets('an exception from verification propagates without storing a passing step', (tester) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    final failure = StateError('verification could not run');
    final agent = fixture.agent(model: _tapModel(_header));

    await expectLater(() => agent.act(_goal, verify: () => throw failure), throwsA(same(failure)));

    expect(fixture.pressed, [_header]);
    expect(agent.steps.single.status, 'failed');
    expect(fixture.store.mutations, 0);
  });

  testWidgets('a replay verification exception propagates without fallback or cache changes', (tester) async {
    final fixture = _Fixture(tester);
    final model = _tapModel(_header);
    await fixture.open();
    await fixture.agent(model: model).act(_goal);

    await fixture.open();
    final failure = StateError('verification could not run');
    final agent = fixture.agent(model: model);
    await expectLater(() => agent.act(_goal, verify: () => throw failure), throwsA(same(failure)));

    expect(fixture.pressed, [_header]);
    expect(agent.steps.single.status, 'failed');
    expect(agent.steps.single.data['cache'], isNot('hit'));
    expect(model.requests, hasLength(1));
    expect(fixture.store.mutations, 1);
  });

  testWidgets('work before verification returns a future counts toward the step timeout', (tester) async {
    final fixture = _Fixture(tester);
    await fixture.open();
    final entered = Completer<void>();
    final pending = Completer<bool>();
    final agent = fixture.agent(model: _tapModel(_header));
    const timeout = Duration(seconds: 4);
    final deadline = tester.binding.clock.now().add(timeout);
    final result = expectLater(
      () => agent.act(
        _goal,
        timeout: timeout,
        verify: () => tester.pump(const Duration(seconds: 1)).then((_) {
          entered.complete();
          return pending.future;
        }),
      ),
      throwsA(_error(AgentErrorCode.stepTimeout)),
    );

    await entered.future;
    await tester.pump(deadline.difference(tester.binding.clock.now()) + const Duration(milliseconds: 1));
    final statusAtDeadline = agent.steps.single.status;
    pending.complete(true);
    await result;
    await tester.pump();

    expect(fixture.pressed, [_header]);
    expect(statusAtDeadline, 'failed');
    expect(fixture.store.mutations, 0);
  });
}

Matcher _error(String code) => isA<AgentError>().having((error) => error.code, 'code', code);

String _withUnavailableAction(String recording) {
  final tape = (jsonDecode(recording) as Map).cast<String, Object?>();
  (tape['actions'] as List).add({'name': 'unavailableAction', 'summary': 'Unavailable action'});
  return jsonEncode(tape);
}

ToolCallPart _pass() => call('complete_step', {'status': 'passed', 'summary': 'Opened sign-in.'});

ScriptedModel _tapModel(String name) => ScriptedModel((request, _) {
  final node = nodeId(transcriptOf(request), 'button "$name"');
  return tools([
    call('tap', {'target': node}),
    _pass(),
  ]);
});

class _TapExecutor implements StepExecutor {
  @override
  Future<StepVerdict> runStep(StepExecutorContext context) async {
    final observation = await context.observe();
    final target = observation.root.descendantsAndSelf.singleWhere((node) => node.name == _header);
    await context.actions.tap(target.id);
    return const StepVerdict(status: StepVerdictStatus.passed, summary: 'Opened sign-in.');
  }
}

class _Fixture {
  _Fixture(this.tester);

  final WidgetTester tester;
  final pressed = <String>[];
  final store = _CountingStore();

  bool verify() => pressed.length == 1 && pressed.single == _header && find.text(_destination).evaluate().length == 1;

  Future<void> open() async {
    pressed.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        routes: {'/sign-in': (_) => const Scaffold(body: Text(_destination))},
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                for (final name in [_header, _alternate])
                  TextButton(
                    onPressed: () {
                      pressed.add(name);
                      Navigator.of(context).pushNamed('/sign-in');
                    },
                    child: Text(name),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Agent agent({LanguageModel? model, StepExecutor? executor, bool strict = false}) => Agent(
    tester,
    E2EConfig(
      cache: CacheConfig(mode: strict ? CacheMode.readOnly : CacheMode.readWrite, strict: strict, store: store),
      agents: {'default': AgentConfig(model: model, executor: executor)},
    ),
  );
}

class _CountingStore implements CacheStore {
  final entries = <String, String>{};
  var mutations = 0;

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String entry) async {
    mutations++;
    entries[key] = entry;
  }

  @override
  Future<void> delete(String key) async {
    mutations++;
    entries.remove(key);
  }
}
