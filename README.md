# e2e_flutter

[![pub package](https://img.shields.io/pub/v/e2e_flutter.svg)](https://pub.dev/packages/e2e_flutter)
[![CI](https://github.com/Harineko0/e2e_flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/Harineko0/e2e_flutter/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

Agentic end-to-end testing for Flutter apps on Android and iOS: an LLM agent inside your `testWidgets` tests.
Describe a goal in natural language, and the agent drives the app to reach it. Check the result with the finders and
matchers you already use.

[日本語版 README](README.ja.md)

```dart
import 'package:e2e_flutter/e2e_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:my_app/main.dart' as app;

import 'e2e_config.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the Done filter shows only completed todos', (tester) async {
    app.main();
    await tester.pumpAndSettle();
    final agent = Agent(tester, e2e);

    await agent.act('add todos "Buy milk" and "Walk the dog"');
    await agent.act('complete "Buy milk"');
    await agent.waitFor('"Buy milk" is completed and "Walk the dog" is open');

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.byType(CheckboxListTile), findsOneWidget);
    await agent.assertThat('the only todo listed is "Buy milk"');
  });
}
```

The test runner, the app launch, finders, gestures, and `expect` are all `flutter_test` and `integration_test`.
`e2e_flutter` adds one object, `Agent`, so it fits into the test suite you already have. Add an agent step to an
existing test, or write a new test that mixes both.

The agent is a Dart port of the `agent` of the npm package [`e2e`](https://www.npmjs.com/package/e2e) (v0.25.0).
It keeps that package's `act` / `assert` / `waitFor` / `extract` API, agent prompts, screen format, and replay
cache. It is an independent port, not affiliated with or endorsed by the authors of `e2e`.

## How it works

The agent runs inside the app's process, on the `WidgetTester` your test already has:

- **Screen:** the app's Flutter semantics tree becomes the node tree the npm package shows its agent, for example
  `#n42 button "Add" [disabled]`. Roles use the same vocabulary: `button`, `textbox`, `checkbox`, `listitem`, and
  so on.
- **Actions:** taps, drags, and swipes go through the `WidgetTester` at screen points, so they pass through hit
  testing like a real touch. Text goes straight into the focused `EditableText`.
- **Model calls:** the device calls the LLM API over HTTPS.

| Step | API | Model call |
| --- | --- | --- |
| Goal | `agent.act` | Yes, unless the replay cache replays it |
| Judgment | `agent.assertThat`, `agent.waitFor`, `agent.extract` | Yes |
| Everything else | `flutter_test`: `find`, `tester.tap`, `expect`, ... | No |

## Install

```yaml
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
  e2e_flutter: ^0.2.0

flutter:
  assets:
    - .e2e/cache/entries.json # the replay cache; start with a file holding {}
```

Requires Flutter 3.35 or later.

## Configure

`E2EConfig` holds what every agent shares: the models, the replay cache, and secrets.

```dart
// integration_test/e2e_config.dart
import 'package:e2e_flutter/e2e_flutter.dart';

// A device cannot read the host's environment: pass keys with --dart-define.
const vertexKey = String.fromEnvironment('VERTEX_API_KEY');

final e2e = E2EConfig(
  identity: 'com.example.app', // joins every replay-cache key
  agents: {
    'default': AgentConfig(
      model: vertex('gemini-3.5-flash', apiKey: vertexKey, thinkingLevel: 'low'),
      context: '"Add" creates a todo from the "New todo" field.',
    ),
  },
  secrets: {'apiKey': const String.fromEnvironment('API_KEY')},
  credentials: {
    'admin': CredentialConfig(username: 'ada@example.test', password: const String.fromEnvironment('ADMIN_PASSWORD')),
  },
);
```

Make an agent inside a test, once the app is on screen. The agent reads whatever the tester pumped, however it
was started:

```dart
final agent = Agent(tester, e2e);                    // the 'default' agent
final admin = Agent(tester, e2e, name: 'admin');     // another entry of `agents`
final scoped = Agent(tester, e2e, context: 'The user is on the free plan.');
```

### Models

| Provider | Factory |
| --- | --- |
| Anthropic | `anthropic('claude-sonnet-5-5', apiKey: ...)` |
| OpenAI | `openai('gpt-5.5-mini', apiKey: ...)` |
| Gemini API | `google('gemini-3.5-flash', apiKey: ..., thinkingLevel: 'low')` |
| Gemini on Vertex AI | `vertex('gemini-3.5-flash', apiKey: ...)`. The API key must be bound to a service account. |
| OpenRouter | `openrouter('anthropic/claude-sonnet-5.5', apiKey: ...)` |
| Any OpenAI-compatible server | `openaiCompatible('llama3.3', baseUrl: Uri.parse('http://10.0.2.2:11434/v1'))` |
| Anything else | Implement `LanguageModel`. |

`AgentConfig(judge: ...)` gives judgments a model of their own. For Gemini 3, `thinkingLevel: 'low'` makes each
agent turn noticeably faster.

### Driver

To write the replay cache and the step report back to your project, run through a driver:

```dart
// test_driver/integration_test.dart
import 'package:e2e_flutter/driver.dart';

Future<void> main() => e2eDriver();
```

## Run

```bash
# Fast iteration
flutter test integration_test -d <device> --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY

# Write .e2e/cache/entries.json and .e2e/report.json back to the project
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/todo_e2e_test.dart -d <device> \
  --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY
```

| Flag | Effect |
| --- | --- |
| `--dart-define=CI=true` | The cache becomes read-only unless `CacheConfig(mode:)` says otherwise. |
| `--dart-define=E2E_STRICT_CACHE=true` | A recording that no longer replays fails with `REPLAY_STALE` (also `CacheConfig(strict: true)`). |
| `--dart-define=E2E_DEBUG=true` | Prints every model call with its time and token counts, and every action with its time. |

Each step prints one line to the console: `[e2e] ✓ agent.act add the todo "Buy milk" 2140ms (modelCalls: 1, ...)`.

[`example/`](example) has a working setup for a todo app. `todo_e2e_test.dart` has a plain finder test and an agent
test, which runs when a key is set. `offline_agent_test.dart` runs the agent and the cache with a scripted model
and no API key.

## Writing tests

### Goals

`agent.act` takes one goal and performs the actions it needs. It returns an `ActResult` when the goal is reached
and throws an `AgentError` when it fails. Keep each goal atomic, and check its outcome afterward:

```dart
await agent.act('open the Pro plan');
await agent.act('set the seats to {seats}', params: {'seats': 3});
expect(find.text('3 seats'), findsOneWidget);
```

Use `verify` when a Flutter check should decide whether the step can pass and be cached:

```dart
await agent.act(
  'set the seats to {seats}',
  params: {'seats': 3},
  verify: () => find.text('3 seats').evaluate().length == 1,
);
```

The callback can be synchronous or asynchronous and uses the remaining step timeout. If the exact control
matters, also verify the operation using evidence collected with `onBeforeAction` and `onAction`.
Returning false throws `ASSERTION_FAILED` after a model or executor verdict and `REPLAY_STALE` after a
complete replay. A completed replay rejected by the callback ends without model fallback. The check runs
before recording or reporting a cache hit. Existing entries keep their keys and are checked at replay time.
Actions already performed stay applied.

Values that change every run go in `unique()`, so the cache can still replay the step. Secrets go in as handles.
The model sees only a secret's name, and the agent fills in the value:

```dart
await agent.act('sign up with {email} and {password}', params: {
  'email': unique('ada+${DateTime.now().millisecondsSinceEpoch}@example.test'),
  'password': credentials.user('admin').password,
});
```

### Judgments

Use a judgment for what a finder cannot easily say:

```dart
await agent.assertThat('the dashboard shows a trial badge');
await agent.assertThat('the chart trends upward', vision: true);
await agent.waitFor('a download link appears', timeout: const Duration(minutes: 2));

final data = await agent.extract('every todo title', schema: z.object({'titles': z.array(z.string())}));
expect(data['titles'], contains('Buy milk'));
```

A judgment answers `holds`, `fails`, or `inconclusive`. It sees the current screen, never the earlier steps.

### Mixing with flutter_test

The agent and the tester act on the same widget tree, so the steps mix freely:

```dart
await tester.enterText(find.byKey(const Key('email')), 'ada@example.test');
await agent.act('finish signing in');
await tester.pumpAndSettle();
expect(find.byType(HomePage), findsOneWidget);
```

`Semantics(identifier: ...)` shows up in the agent's screen as `testid="..."`, and a recorded step replays by it.
To see the screen as the agent does, print `await agent.tree()`.

## API mapping

| npm `e2e` | `e2e_flutter` |
| --- | --- |
| `test('t', async ({ agent }) => {})` | `testWidgets('t', (tester) async { final agent = Agent(tester, e2e); })` |
| `agent.act(goal, { params, maxSteps, onAction })` | `agent.act(goal, params: {...}, maxSteps: 10, onAction: (e) {})` |
| `agent.assert(stmt, { vision, explore })` | `agent.assertThat(stmt, vision: true, explore: true)`, because `assert` is reserved in Dart |
| `agent.waitFor(cond, { timeout, interval })` | `agent.waitFor(cond, timeout: ..., interval: ...)` |
| `agent.extract(…, { schema: z.object(…) })` | `agent.extract(…, schema: z.object({...}))` |
| `{ agent: 'name' }` option | `agent: 'name'` per call, or `Agent(tester, e2e, name: 'name')` |
| `agents` / `cache` / `secrets` / `credentials` in `e2e.config.ts` | `E2EConfig(agents:, cache:, secrets:, credentials:)` |
| `secrets`, `credentials`, `unique`, `AgentError`, error codes | Same names and codes |
| `defineTool` (`e2e/agent`) | `defineTool(description:, inputSchema: z.object({...}), execute: (input, ctx) async {})` |
| Zod / Standard Schema | `z.object`, `z.string`, `z.number`, `z.integer`, `z.boolean`, `z.array`, `z.enumOf`, `.optional()`, `.nullable()`, `.describe()`, `.transform()` |
| `test`, `describe`, hooks, fixtures, `app`, `device`, `screen`, `expect` | `flutter_test` and `integration_test`: `testWidgets`, `group`, `setUp`, `find`, `tester`, `expect` |

## The replay cache

When an `agent.act` step passes, the actions it took are recorded by role, name, and test id, since node ids do
not survive a relaunch. On the next run, if the app starts on the same screen (`<identity> / <screen title>`), the
step replays with no model call. If a recorded target is missing, the agent takes over from where the replay
stopped. With `strict`, the step fails with `REPLAY_STALE` instead.

- On a device, entries are read from the `.e2e/cache/entries.json` asset. `e2eDriver()` merges new entries into
  that file on the host. Commit it, and CI replays without a model.
- In a host `flutter test` run, the same file is read and written directly.
- To keep entries elsewhere, pass your own `CacheStore` as `CacheConfig(store: ...)`.

## Devices and emulators

- A node under the soft keyboard is `[hidden]`, as in the npm package. On a small screen the keyboard can hide a
  whole list, and a judgment then answers that the item is not visible. Unfocus the field first
  (`FocusManager.instance.primaryFocus?.unfocus()`).
- Connections to the model are reused, but one idle for 4 seconds is closed. Emulator NATs drop idle connections
  without a reset.
- A request with no answer within `stallTimeout` (20 seconds by default) is cut off and sent once more on a new
  connection.
- A rate limit (429) or a 5xx response is retried up to three times, after 2, 4, and 8 seconds, while the step
  deadline allows.

## Differences from `e2e`

- Only the agent is ported. The test runner, fixtures, locators, and `expect` are `flutter_test`'s.
- The agent runs in-process, so it cannot drive anything outside the app: system dialogs, permission prompts,
  other apps, the home screen.
- Screen recording is not supported. Screenshots and vision input are.
- `agent.assert` is `agent.assertThat`. Options objects are named arguments.
- `agent.act(..., verify: ...)` can require a Flutter check before the step passes or updates the cache.

Not ported: the CLI (`init`, `doctor`, `explore`, `bug-bash`), the MCP server, the web and desktop engines, the
reporters, telemetry, and OAuth subscription login.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Parts of this package (the agent policy and prompt
text, the screen format, and the API shape) are derived from [`e2e`](https://github.com/e2e-inc/e2e), Copyright 2026
TesterArmy, Inc., licensed under the Apache License 2.0.
