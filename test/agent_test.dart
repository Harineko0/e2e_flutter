import 'package:e2e_flutter/e2e_flutter.dart';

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

void main() {
  useConfig(
    defineConfig(
      E2EConfig(
        targets: [
          Target(
            app: TargetApp(builder: () => const TodoApp(), bundleId: 'com.example.todos'),
          ),
        ],
        agents: {
          'default': AgentConfig(model: actModel, context: 'The app is a todo list.'),
          'scripted': AgentConfig(model: scripted),
          'holds': AgentConfig(model: ScriptedModel(judge('holds'))),
          'fails': AgentConfig(model: ScriptedModel(judge('fails'))),
          'inconclusive': AgentConfig(model: ScriptedModel(judge('inconclusive'))),
        },
        cache: CacheConfig(mode: CacheMode.readWrite, store: store),
        secrets: {'apiKey': 'sk-test-123456'},
      ),
    ),
  );

  describe('agent.act', () {
    test('drives the app to the goal and records it', (f) async {
      final Fixtures(:app, :agent, :screen) = f;
      await app.open();
      final calls = actModel.requests.length;
      final result = await agent.act('add the todo "Buy milk"');
      expect(result.actions).toBe(2);
      expect(result.modelCalls).toBe(1);
      expect(result.cache?.status).toBe('recorded');
      expect(actModel.requests.length).toBe(calls + 1);
      await expect(screen.getByRole('checkbox', name: 'Buy milk')).toBeVisible();

      final opening = transcriptOf(actModel.requests.last);
      expect(opening).toContain('Execute this test step: add the todo "Buy milk"');
      expect(opening).toContain('Test: agent.act > drives the app to the goal and records it');
      expect(actModel.requests.last.system).toContain('<project-context>\nThe app is a todo list.');
    });

    test('replays the recording with no model call', (f) async {
      final Fixtures(:app, :agent, :screen) = f;
      expect(store.entries.length).toBe(1);
      await app.open();
      final calls = actModel.requests.length;
      final result = await agent.act('add the todo "Buy milk"');
      expect(result.modelCalls).toBe(0);
      expect(result.cache?.status).toBe('hit');
      expect(actModel.requests.length).toBe(calls);
      await expect(screen.getByRole('checkbox', name: 'Buy milk')).toBeVisible();
    });

    test('a failed verdict throws with its code', agent: 'scripted', (f) async {
      await f.app.open();
      final model = ScriptedModel(
        (_, _) => tools([
          call('complete_step', {
            'status': 'failed',
            'summary': 'There is no Pro plan.',
            'errorCode': 'ASSERTION_FAILED',
          }),
        ]),
      );
      scripted.current = model;
      final agent = f.agent;
      Object? error;
      try {
        await agent.act('upgrade to the Pro plan');
      } catch (e) {
        error = e;
      }
      expect(isAgentError(error, AgentErrorCode.assertionFailed)).toBe(true);
      expect((error as AgentError).status).toBe(StepVerdictStatus.failed);
    });

    test('a step that never concludes runs out of budget', agent: 'scripted', (f) async {
      await f.app.open();
      final model = ScriptedModel((_, _) => tools([call('observe', {})]));
      scripted.current = model;
      final agent = f.agent;
      Object? error;
      try {
        await agent.act('wait for nothing', maxModelCalls: 3);
      } catch (e) {
        error = e;
      }
      expect((error as AgentError).code).toBe(AgentErrorCode.stepBudgetExhausted);
      expect(model.requests.length).toBe(3);
      expect(model.requests.last.toolChoice.toolName).toBe('complete_step');
    });

    test('a secret param is filled by name, never shown', agent: 'scripted', (f) async {
      await f.app.open();
      final model = ScriptedModel((request, n) {
        final text = transcriptOf(request);
        if (n == 1) {
          expect(text).toContain('Secrets to fill with type_secret, by name: "apiKey"');
          expect(text).not.toContain('sk-test-123456');
          return tools([
            call('type_secret', {'target': nodeId(text, 'textbox'), 'name': 'apiKey'}),
          ]);
        }
        expect(text).not.toContain('sk-test-123456');
        expect(text).toContain('<secret:apiKey>');
        return tools([
          call('complete_step', {'status': 'passed', 'summary': 'Filled the key.'}),
        ]);
      });
      scripted.current = model;
      final agent = f.agent;
      await agent.act('enter the API key {key}', params: {'key': secrets.get('apiKey')});
      expect(model.requests.length).toBe(2);
    });
  });

  describe('judgments', () {
    test('assertThat holds, fails, and is inconclusive', (f) async {
      final Fixtures(:app, :agent) = f;
      await app.open();
      await agent.assertThat('the list is empty', agent: 'holds');
      for (final (name, code) in [
        ('fails', AgentErrorCode.assertionFailed),
        ('inconclusive', AgentErrorCode.assertionInconclusive),
      ]) {
        Object? error;
        try {
          await agent.assertThat('the list is empty', agent: name);
        } catch (e) {
          error = e;
        }
        expect((error as AgentError).code).toBe(code);
      }
    });

    test('assertThat repairs a malformed answer once', agent: 'scripted', (f) async {
      await f.app.open();
      final model = ScriptedModel(
        (_, n) => n == 1
            ? const ModelResponse(text: 'yes it holds')
            : json({'protocolVersion': 'agent-judgment-2', 'explanation': 'empty', 'verdict': 'holds'}),
      );
      scripted.current = model;
      await f.agent.assertThat('the list is empty');
      expect(model.requests.length).toBe(2);
      expect(transcriptOf(model.requests.last)).toContain('<previous-attempt-rejected>');
    });

    test('waitFor judges only when the screen changes', agent: 'scripted', (f) async {
      final Fixtures(:app, :screen) = f;
      await app.open();
      final model = ScriptedModel((request, _) {
        final saving = transcriptOf(request).contains('Saving…');
        return json({
          'protocolVersion': 'agent-judgment-2',
          'explanation': saving ? 'saving' : 'idle',
          'verdict': saving ? 'fails' : 'holds',
        });
      });
      await screen.getByRole('button', name: 'Save').tap();
      scripted.current = model;
      await f.agent.waitFor(
        'the save finished',
        interval: const Duration(milliseconds: 200),
        timeout: const Duration(seconds: 10),
      );
      expect(model.requests.length).toBeLessThanOrEqual(3);
    });

    test('extract returns schema-valid data', agent: 'scripted', (f) async {
      final Fixtures(:app, :screen) = f;
      await app.open();
      for (final title in ['Buy milk', 'Walk the dog']) {
        await screen.getByLabel('New todo').fill(title);
        await screen.getByRole('button', name: 'Add').tap();
      }
      final model = ScriptedModel((request, _) {
        final text = transcriptOf(request);
        final titles = RegExp(r'checkbox "([^"]+)"').allMatches(text).map((m) => m.group(1)).toList();
        return json({
          'found': true,
          'value': {'titles': titles},
          'missing': null,
        });
      });
      scripted.current = model;
      final data = await f.agent.extract('every todo title', schema: z.object({'titles': z.array(z.string())}));
      expect(data['titles']).toEqual(['Buy milk', 'Walk the dog']);
    });

    test('extract reports missing data as inconclusive', agent: 'scripted', (f) async {
      await f.app.open();
      final model = ScriptedModel((_, _) => json({'found': false, 'value': null, 'missing': 'no prices on screen'}));
      Object? error;
      scripted.current = model;
      try {
        await f.agent.extract('the price', schema: z.number());
      } catch (e) {
        error = e;
      }
      expect((error as AgentError).code).toBe(AgentErrorCode.assertionInconclusive);
      expect(error.message).toContain('no prices on screen');
    });

    test('an exploring assertion scrolls with read-only tools', agent: 'scripted', (f) async {
      await f.app.open();
      final model = ScriptedModel((request, n) {
        expect(request.tools.map((t) => t.name)).not.toContain('tap');
        return n == 1
            ? tools([
                call('scroll', {'direction': 'down'}),
              ])
            : tools([
                call('complete_step', {'status': 'passed', 'summary': 'The list is empty.'}),
              ]);
      });
      scripted.current = model;
      await f.agent.assertThat('the list is empty', explore: true);
      expect(model.requests.length).toBe(2);
    });

    test('no configured agent is MODEL_UNAVAILABLE', (f) async {
      await f.app.open();
      Object? error;
      try {
        await f.agent.act('do something', agent: 'missing');
      } catch (e) {
        error = e;
      }
      expect((error as AgentError).code).toBe(AgentErrorCode.modelUnavailable);
    });
  });
}
