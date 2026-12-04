import 'package:e2e_flutter/e2e_flutter.dart';
// material.dart is deprecated on newer Flutter in favor of package:material_ui; the
// package supports Flutter 3.35, where material_ui is not available.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/scripted_model.dart';
import 'support/todo_app.dart';

/// Acts like a model that adds the todo the step names: it types the title
/// into the text field and taps Add, then concludes in the same turn.
ModelResponse addTodo(ModelRequest request, int n) {
  final text = transcriptOf(request);
  final title = RegExp(r'add the todo "([^"]+)"').firstMatch(text)!.group(1)!;
  return tools([
    call('type', {'target': nodeId(text, 'textbox "New todo"'), 'value': title}, 0),
    call('tap', {'target': nodeId(text, 'button "Add"')}, 1),
    call('complete_step', {'status': 'passed', 'summary': 'Added "$title".'}, 2),
  ]);
}

ModelResponse Function(ModelRequest, int) judge(String verdict) =>
    (request, _) => json({'protocolVersion': 'agent-judgment-2', 'explanation': 'judged $verdict', 'verdict': verdict});

final actModel = ScriptedModel(addTodo);
final scripted = SwitchModel();
final store = MemoryCacheStore();

final e2e = E2EConfig(
  agents: {
    'default': AgentConfig(model: actModel, context: 'The app is a todo list.'),
    'scripted': AgentConfig(model: scripted),
    'holds': AgentConfig(model: ScriptedModel(judge('holds'))),
    'fails': AgentConfig(model: ScriptedModel(judge('fails'))),
    'inconclusive': AgentConfig(model: ScriptedModel(judge('inconclusive'))),
  },
  cache: CacheConfig(mode: CacheMode.readWrite, store: store),
  secrets: {'apiKey': 'sk-test-123456'},
  identity: 'com.example.todos',
);

/// Adds [titles] the way any widget test does: no agent involved.
Future<void> addTodos(WidgetTester tester, List<String> titles) async {
  for (final title in titles) {
    await tester.enterText(find.byType(TextField), title);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Add'));
    await tester.pumpAndSettle();
  }
}

Future<Object?> errorOf(Future<void> Function() body) async {
  try {
    await body();
  } catch (e) {
    return e;
  }
  return null;
}

void main() {
  group('agent.act', () {
    testWidgets('drives the app to the goal and records it', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final agent = Agent(tester, e2e);
      final calls = actModel.requests.length;
      final result = await agent.act('add the todo "Buy milk"');
      expect(result.actions, 2);
      expect(result.modelCalls, 1);
      expect(result.cache?.status, 'recorded');
      expect(actModel.requests.length, calls + 1);
      expect(find.widgetWithText(CheckboxListTile, 'Buy milk'), findsOneWidget);

      final opening = transcriptOf(actModel.requests.last);
      expect(opening, contains('Execute this test step: add the todo "Buy milk"'));
      expect(opening, contains('Test: drives the app to the goal and records it'));
      expect(actModel.requests.last.system, contains('<project-context>\nThe app is a todo list.'));
      expect(store.entries, hasLength(1));
    });

    testWidgets('replays the recording with no model call', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final agent = Agent(tester, e2e);
      final calls = actModel.requests.length;
      final result = await agent.act('add the todo "Buy milk"');
      expect(result.modelCalls, 0);
      expect(result.cache?.status, 'hit');
      expect(actModel.requests.length, calls);
      expect(find.widgetWithText(CheckboxListTile, 'Buy milk'), findsOneWidget);
    });

    testWidgets('step reports include time spent waiting for the model', (tester) async {
      await tester.pumpWidget(const TodoApp());
      const responseDelay = Duration(milliseconds: 500);
      final agent = Agent(
        tester,
        E2EConfig(
          agents: {'default': AgentConfig(model: _DelayedModel(responseDelay))},
          cache: const CacheConfig(mode: CacheMode.off),
        ),
      );

      await agent.assertThat('the list is empty');
      expect(agent.steps.single.duration, greaterThanOrEqualTo(responseDelay));
    });

    testWidgets('mixes with flutter_test actions in one test', (tester) async {
      await tester.pumpWidget(const TodoApp());
      await addTodos(tester, ['Walk the dog']);
      final agent = Agent(tester, e2e, context: 'One todo already exists.');
      await agent.act('add the todo "Feed the cat"');
      expect(find.byType(CheckboxListTile), findsNWidgets(2));
      expect(find.text('2 remaining'), findsOneWidget);
      expect(actModel.requests.last.system, contains('One todo already exists.'));
    });

    testWidgets('a failed verdict throws with its code', (tester) async {
      await tester.pumpWidget(const TodoApp());
      scripted.current = ScriptedModel(
        (_, _) => tools([
          call('complete_step', {
            'status': 'failed',
            'summary': 'There is no Pro plan.',
            'errorCode': 'ASSERTION_FAILED',
          }),
        ]),
      );
      final agent = Agent(tester, e2e, name: 'scripted');
      final error = await errorOf(() => agent.act('upgrade to the Pro plan'));
      expect(isAgentError(error, AgentErrorCode.assertionFailed), isTrue);
      expect((error! as AgentError).status, StepVerdictStatus.failed);
      expect(agent.steps.single.status, 'failed');
    });

    testWidgets('a step that never concludes runs out of budget', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final model = ScriptedModel((_, _) => tools([call('observe', {})]));
      scripted.current = model;
      final agent = Agent(tester, e2e, name: 'scripted');
      final error = await errorOf(() => agent.act('wait for nothing', maxModelCalls: 3));
      expect((error! as AgentError).code, AgentErrorCode.stepBudgetExhausted);
      expect(model.requests.length, 3);
      expect(model.requests.last.toolChoice.toolName, 'complete_step');
    });

    testWidgets('a secret param is filled by name, never shown', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final model = ScriptedModel((request, n) {
        final text = transcriptOf(request);
        expect(text, isNot(contains('sk-test-123456')));
        if (n == 1) {
          expect(text, contains('Secrets to fill with type_secret, by name: "apiKey"'));
          return tools([
            call('type_secret', {'target': nodeId(text, 'textbox'), 'name': 'apiKey'}),
          ]);
        }
        expect(text, contains('<secret:apiKey>'));
        return tools([
          call('complete_step', {'status': 'passed', 'summary': 'Filled the key.'}),
        ]);
      });
      scripted.current = model;
      final agent = Agent(tester, e2e, name: 'scripted');
      await agent.act('enter the API key {key}', params: {'key': secrets.get('apiKey')});
      expect(model.requests.length, 2);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'sk-test-123456');
      final tree = await agent.tree();
      expect(tree, contains('<secret:apiKey>'));
      expect(tree, isNot(contains('sk-test-123456')));
    });

    testWidgets('no configured agent is MODEL_UNAVAILABLE', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final error = await errorOf(() => Agent(tester, e2e, name: 'missing').act('do something'));
      expect((error! as AgentError).code, AgentErrorCode.modelUnavailable);
    });
  });

  group('judgments', () {
    testWidgets('assertThat holds, fails, and is inconclusive', (tester) async {
      await tester.pumpWidget(const TodoApp());
      await Agent(tester, e2e, name: 'holds').assertThat('the list is empty');
      for (final (name, code) in [
        ('fails', AgentErrorCode.assertionFailed),
        ('inconclusive', AgentErrorCode.assertionInconclusive),
      ]) {
        final error = await errorOf(() => Agent(tester, e2e).assertThat('the list is empty', agent: name));
        expect((error! as AgentError).code, code);
      }
    });

    testWidgets('assertThat repairs a malformed answer once', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final model = ScriptedModel(
        (_, n) => n == 1
            ? const ModelResponse(text: 'yes it holds')
            : json({'protocolVersion': 'agent-judgment-2', 'explanation': 'empty', 'verdict': 'holds'}),
      );
      scripted.current = model;
      await Agent(tester, e2e, name: 'scripted').assertThat('the list is empty');
      expect(model.requests.length, 2);
      expect(transcriptOf(model.requests.last), contains('<previous-attempt-rejected>'));
    });

    testWidgets('waitFor judges only when the screen changes', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final model = ScriptedModel((request, _) {
        final saving = transcriptOf(request).contains('Saving…');
        return json({
          'protocolVersion': 'agent-judgment-2',
          'explanation': saving ? 'saving' : 'idle',
          'verdict': saving ? 'fails' : 'holds',
        });
      });
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('Saving…'), findsOneWidget);
      scripted.current = model;
      await Agent(
        tester,
        e2e,
        name: 'scripted',
      ).waitFor('the save finished', interval: const Duration(milliseconds: 200), timeout: const Duration(seconds: 10));
      expect(model.requests.length, lessThanOrEqualTo(3));
      expect(find.text('Saving…'), findsNothing);
    });

    testWidgets('extract returns schema-valid data', (tester) async {
      await tester.pumpWidget(const TodoApp());
      await addTodos(tester, ['Buy milk', 'Walk the dog']);
      scripted.current = ScriptedModel((request, _) {
        final titles = RegExp(r'checkbox "([^"]+)"').allMatches(transcriptOf(request)).map((m) => m.group(1)).toList();
        return json({
          'found': true,
          'value': {'titles': titles},
          'missing': null,
        });
      });
      final data = await Agent(
        tester,
        e2e,
        name: 'scripted',
      ).extract('every todo title', schema: z.object({'titles': z.array(z.string())}));
      expect(data['titles'], ['Buy milk', 'Walk the dog']);
    });

    testWidgets('extract reports missing data as inconclusive', (tester) async {
      await tester.pumpWidget(const TodoApp());
      scripted.current = ScriptedModel(
        (_, _) => json({'found': false, 'value': null, 'missing': 'no prices on screen'}),
      );
      final error = await errorOf(() => Agent(tester, e2e, name: 'scripted').extract('the price', schema: z.number()));
      expect((error! as AgentError).code, AgentErrorCode.assertionInconclusive);
      expect(error.toString(), contains('no prices on screen'));
    });

    testWidgets('an exploring assertion scrolls with read-only tools', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final model = ScriptedModel((request, n) {
        expect(request.tools.map((t) => t.name), isNot(contains('tap')));
        return n == 1
            ? tools([
                call('scroll', {'direction': 'down'}),
              ])
            : tools([
                call('complete_step', {'status': 'passed', 'summary': 'The list is empty.'}),
              ]);
      });
      scripted.current = model;
      await Agent(tester, e2e, name: 'scripted').assertThat('the list is empty', explore: true);
      expect(model.requests.length, 2);
    });
  });

  group('the screen as the agent reads it', () {
    testWidgets('lists roles, names, and test ids', (tester) async {
      await tester.pumpWidget(const TodoApp());
      final tree = await Agent(tester, e2e).tree();
      expect(tree, contains('textbox "New todo"'));
      expect(tree, contains('testid="new-todo"'));
      expect(tree, matches(RegExp(r'#n\d+ button "Add"')));
    });

    testWidgets('follows navigation the test did itself', (tester) async {
      await tester.pumpWidget(const TodoApp());
      await tester.tap(find.byTooltip('About'));
      await tester.pumpAndSettle();
      final tree = await Agent(tester, e2e).tree();
      expect(tree, contains('Version 1.2.3'));
    });
  });
}

class _DelayedModel extends LanguageModel {
  _DelayedModel(this.delay);

  final Duration delay;

  @override
  String get modelId => 'delayed';

  @override
  String get provider => 'scripted';

  @override
  Future<ModelResponse> generate(ModelRequest request) async {
    await Future<void>.delayed(delay);
    return judge('holds')(request, 0);
  }
}
