// Runs the agent loop on a device with no API key: a scripted model reads
// the screen the agent is shown and answers with tool calls. It checks a
// setup end to end, cache included:
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/offline_agent_test.dart \
//     --dart-define=E2E_DEFAULT_STORE=true -d <device>
//
// writes the recording to .e2e/cache/entries.json; the next build replays it.
import 'package:e2e_example/todo_app.dart';
import 'package:e2e_flutter/e2e_flutter.dart';

import 'scripted_model.dart';

ModelResponse addTodo(ModelRequest request, int n) {
  final text = transcriptOf(request);
  final title = RegExp(r'add the todo "([^"]+)"').firstMatch(text)!.group(1)!;
  return tools([
    call('type', {
      'target': nodeId(text, 'textbox "New todo"'),
      'value': title,
    }, 0),
    call('tap', {'target': nodeId(text, 'button "Add"')}, 1),
    call('complete_step', {
      'status': 'passed',
      'summary': 'Added "$title".',
    }, 2),
  ]);
}

const defaultStore = bool.fromEnvironment('E2E_DEFAULT_STORE');
final model = ScriptedModel(addTodo);
final judge = ScriptedModel(
  (request, _) => json({
    'protocolVersion': 'agent-judgment-2',
    'explanation': 'checked',
    'verdict': transcriptOf(request).contains('checkbox "Buy milk"')
        ? 'holds'
        : 'fails',
  }),
);

void main() {
  useConfig(
    defineConfig(
      E2EConfig(
        targets: [
          Target(
            app: TargetApp(
              builder: () => const TodoApp(),
              bundleId: 'dev.e2e.e2eExample',
            ),
          ),
        ],
        agents: {'default': AgentConfig(model: model, judge: judge)},
        cache: CacheConfig(
          mode: CacheMode.readWrite,
          store: defaultStore ? null : MemoryCacheStore(),
        ),
      ),
    ),
  );

  test('agent acts, judges, and replays on a device', (f) async {
    final Fixtures(:app, :agent, :screen) = f;
    await app.open();
    final first = await agent.act('add the todo "Buy milk"');
    if (!defaultStore) expect(first.modelCalls).toBe(1);
    await agent.assertThat('a todo "Buy milk" is listed');
    await expect(screen.getByRole('checkbox', name: 'Buy milk')).toBeVisible();
    final shot = await app.screenshot('after-add');
    expect(shot).toMatch(RegExp(r'\.png$'));
    expect(await screen.tree()).toContain('checkbox "Buy milk"');
  });

  test('the recording replays without the model', (f) async {
    final Fixtures(:app, :agent, :screen) = f;
    await app.open();
    final calls = model.requests.length;
    final replay = await agent.act('add the todo "Buy milk"');
    expect(replay.cache?.status).toBe('hit');
    expect(model.requests.length).toBe(calls);
    await expect(screen.getByRole('checkbox', name: 'Buy milk')).toBeVisible();
  });
}
