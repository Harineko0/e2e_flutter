# e2e_flutter

[![pub package](https://img.shields.io/pub/v/e2e_flutter.svg)](https://pub.dev/packages/e2e_flutter)
[![CI](https://github.com/Harineko0/e2e_flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/Harineko0/e2e_flutter/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

Agentic end-to-end testing for Flutter apps on Android and iOS. Describe a goal in natural language and an LLM
agent drives the app to reach it. Then check the result with locators and assertions in the same test.

[日本語版 README](README.ja.md)

```dart
import 'package:e2e_flutter/e2e_flutter.dart';

import 'e2e_config.dart';

void main() {
  useConfig(config);

  test('the Done filter shows only completed todos', (f) async {
    final Fixtures(:app, :agent, :screen) = f;
    await app.open();

    await agent.act('add todos "Buy milk" and "Walk the dog"');
    await agent.act('complete "Buy milk"');
    await agent.waitFor('"Buy milk" is completed and "Walk the dog" is open');

    await screen.getByText('Done').tap();

    await expect(screen.getByTestId('todo')).toHaveCount(1);
    await agent.assertThat('the only todo listed is "Buy milk"');
  });
}
```

`e2e_flutter` is a Dart port of the npm package [`e2e`](https://www.npmjs.com/package/e2e) (v0.25.0). It keeps
that package's API, agent prompts, screen format, and replay cache. It is an independent port, not affiliated with
or endorsed by the authors of `e2e`.

## How it works

The npm package drives simulators and devices from a host-side runner. This port runs inside your app's process, on
top of `integration_test`:

- **Screen:** the app's Flutter semantics tree becomes the same node tree the npm package shows its agent, for
  example `#n42 button "Add" [disabled]`. Roles use the same vocabulary: `button`, `textbox`, `checkbox`,
  `listitem`, and so on.
- **Actions:** taps, drags, and swipes go through `WidgetTester` at screen points, so they pass through hit
  testing like a real touch. Text goes straight into the focused `EditableText`.
- **Model calls:** the device calls the LLM API over HTTPS.

A test mixes three kinds of step:

| Step | API | Model call |
| --- | --- | --- |
| Goal | `agent.act` | Yes, unless the replay cache replays it |
| Judgment | `agent.assertThat`, `agent.waitFor`, `agent.extract` | Yes |
| Locator | `screen` and `expect` | No |

## Install

```yaml
dev_dependencies:
  integration_test:
    sdk: flutter
  e2e_flutter: ^0.1.0

flutter:
  assets:
    - .e2e/cache/entries.json # the replay cache; start with a file holding {}
```

Requires Flutter 3.35 or later.

## Configure

The config takes the place of `e2e.config.ts`:

```dart
// integration_test/e2e_config.dart
import 'package:e2e_flutter/e2e_flutter.dart';
import 'package:my_app/app.dart';

// A device cannot read the host's environment: pass keys with --dart-define.
const vertexKey = String.fromEnvironment('VERTEX_API_KEY');

final config = defineConfig(E2EConfig(
  targets: [
    Target(
      app: TargetApp(
        builder: () => const MyApp(), // or main: app.main
        bundleId: 'com.example.app',
        linkBase: 'myapp://', // app.open('/orders/42') opens myapp://orders/42
        clearState: () async {/* clear SharedPreferences, databases, ... */},
      ),
    ),
  ],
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
));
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

To write the replay cache and the report back to your project, add a driver:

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

| `e2e` CLI | `e2e_flutter` |
| --- | --- |
| `--grep checkout` | `flutter test --plain-name checkout` |
| `--tag smoke` | `--dart-define=E2E_TAG=smoke` |
| `--target ios` | `--dart-define=E2E_TARGET=ios`. By default, the target matching the device's platform. |
| `--strict-cache` | `--dart-define=E2E_STRICT_CACHE=true` or `CacheConfig(strict: true)` |
| `CI=1` | `--dart-define=CI=true` (default retries become 1, the cache becomes read-only) |
| `--debug` | `--dart-define=E2E_DEBUG=true`. Prints every model call with its time and token counts, and every action with its time. |

[`example/`](example) has a working setup for a todo app. `todo_e2e_test.dart` runs locator tests, plus agent tests
when a key is set. `offline_agent_test.dart` runs the agent and the cache with a scripted model and no API key.

## Writing tests

### Goals

`agent.act` takes one goal and performs the actions it needs. It returns an `ActResult` when the goal is reached
and throws an `AgentError` when it fails. Keep each goal atomic, and check its outcome afterward:

```dart
await agent.act('open the Pro plan');
await agent.act('set the seats to {seats}', params: {'seats': 3});
await agent.waitFor('the cart shows the Pro plan with 3 seats');
```

Values that change every run go in `unique()`, so the cache can still replay the step. Secrets go in as handles.
The model sees only a secret's name, and the runner fills in the value:

```dart
await agent.act('sign up with {email} and {password}', params: {
  'email': unique('ada+${DateTime.now().millisecondsSinceEpoch}@example.test'),
  'password': credentials.user('admin').password,
});
```

### Judgments

```dart
await agent.assertThat('the dashboard shows a trial badge');
await agent.assertThat('the chart trends upward', vision: true);
await agent.waitFor('a download link appears', timeout: const Duration(minutes: 2));

final data = await agent.extract('every todo title', schema: z.object({'titles': z.array(z.string())}));
expect(data['titles']).toContain('Buy milk');
```

A judgment answers `holds`, `fails`, or `inconclusive`. It sees the current screen, never the earlier steps.

### Locators

```dart
await screen.getByRole('button', name: 'Sign in').tap();
await screen.getByLabel('Email').fill('ada@example.test');

final row = screen.getByRole('listitem').filter(hasText: 'Design review');
await row.getByRole('button', name: 'Archive').tap();

await screen.swipe(direction: ScrollDirection.up);
await expect(screen.getByRole('status')).toHaveText('2 remaining');
```

`getByTestId` reads `Semantics(identifier: ...)`. Wrap a button's `Semantics` in `MergeSemantics` so the id and the
button role land on one node. An action fails at once when its query matches more than one node; narrow it with
`filter`, `first`, or `nth`.

### Organizing tests

```dart
describe('billing', tags: ['billing'], () {
  beforeEach((f) async => f.app.open('/billing'));

  test('upgrades', retries: 2, timeout: const Duration(seconds: 60), (f) async {
    await f.agent.act('upgrade to Pro');
  });
});

final withWorkspace = test.extend({
  'workspace': Fixture<Workspace>((f, use) async {
    final workspace = await createWorkspace();
    await use(workspace);
    await workspace.delete();
  }),
});
```

## API mapping

| npm `e2e` | `e2e_flutter` |
| --- | --- |
| `test('t', async ({ app, agent, screen }) => {})` | `test('t', (f) async { final Fixtures(:app, :agent, :screen) = f; })` |
| `test('t', { retries: 2 }, fn)` | `test('t', retries: 2, (f) async {})` |
| `describe('g', { tags: ['x'] }, () => {})` | `describe('g', tags: ['x'], () {})` |
| `test.skip`, `fixme`, `fail`, `slow`, `setTimeout`, `todo`, `skipIf`, `runIf`, `each` | Same names. `test.skip('t', fn)` registers a skipped test; `test.skip(cond, reason)` skips a running one. |
| `test.extend({ ws: async ({}, use) => {} })` | `test.extend({'ws': Fixture<Ws>((f, use) async {})})`, read with `f.get<Ws>('ws')` |
| `agent.act(goal, { params, maxSteps, onAction })` | `agent.act(goal, params: {...}, maxSteps: 10, onAction: (e) {})` |
| `agent.assert(stmt, { vision, explore })` | `agent.assertThat(stmt, vision: true, explore: true)`, because `assert` is reserved in Dart |
| `agent.extract(…, { schema: z.object(…) })` | `agent.extract(…, schema: z.object({...}))` |
| `screen.getByRole('button', 'Sign in')` | `screen.getByRole('button', name: 'Sign in')` |
| `filter({ hasText, has })`, `first()`, `nth()`, `or()` | Same names, with named arguments |
| Locator actions and reads | Same names |
| `expect(locator)` matchers | Same names, except `toHaveScreenshot` |
| `expect(value)` matchers, `.not`, `expect.poll`, `expect.soft`, `expect(fn).toPass()` | Same names |
| `expect.any(Number)` | `expect.any<int>()` |
| `secrets`, `credentials`, `unique`, `AgentError`, error codes | Same names and codes |
| `defineTool` (`e2e/agent`) | `defineTool(description:, inputSchema: z.object({...}), execute: (input, ctx) async {})` |
| Zod / Standard Schema | `z.object`, `z.string`, `z.number`, `z.integer`, `z.boolean`, `z.array`, `z.enumOf`, `.optional()`, `.nullable()`, `.describe()`, `.transform()` |

Import only `package:e2e_flutter/e2e_flutter.dart` in a test file. Its `test` and `expect` replace the
`flutter_test` functions of the same names.

## The replay cache

When an `agent.act` step passes, the actions it took are recorded by role, name, and test id, since node ids do
not survive a relaunch. An entry is written only once the whole test passes. On the next run, if the app starts on
the same screen (`<bundleId> / <screen title>`), the step replays with no model call. If a recorded target is
missing, the agent takes over from where the replay stopped. With `strict`, the step fails with `REPLAY_STALE`
instead.

- On a device, entries are read from the `.e2e/cache/entries.json` asset. `e2eDriver()` merges new entries into
  that file on the host. Commit it, and CI replays without a model.
- In a host `flutter test` run, the same file is read and written directly.
- To keep entries elsewhere, pass your own `CacheStore` as `CacheConfig(store: ...)`.

## Devices and emulators

- A node under the soft keyboard is `[hidden]`, as in the npm package. On a small screen the keyboard can hide a
  whole list, and a judgment then answers that the item is not visible. Call `device.dismissKeyboard()` before
  checking.
- Connections to the model are reused, but one idle for 4 seconds is closed. Emulator NATs drop idle connections
  without a reset.
- A request with no answer within `stallTimeout` (20 seconds by default) is cut off and sent once more on a new
  connection.
- A rate limit (429) or a 5xx response is retried twice, after 2 and 4 seconds.

## Differences from `e2e`

Because the engine runs in-process:

- It cannot drive anything outside the app: system dialogs, permission prompts, other apps, the home screen,
  network settings. `device.setNetwork` and similar fail with `UNSUPPORTED_CAPABILITY`.
- There are no `launchArguments` or `permissions`. `app.open()` relaunches the app as a new widget tree. Clear
  persisted data with `TargetApp.clearState`.
- Screen recording and `toHaveScreenshot` are not supported. Screenshots and vision input are.
- `selectOption`, `setInputFiles`, `hover`, and `secondaryTap` are not supported, as in the npm package's mobile
  engine.

Because of Dart:

- `agent.assert` is `agent.assertThat`.
- Overloads that take options as an object take named arguments.
- There is no `test.for`; a `test.each` body always takes `(row, fixtures)`.
- Every fixture of a `test.extend` is set up for each test, in declaration order, whether or not the test uses it.

Because it runs on `flutter_test`:

- A file's tests run one after another on one device. `serial` and `parallel` are accepted and have no effect.
- `test.only` is rejected in CI but does not narrow a local run.
- Retries use `testWidgets(retry:)`, relaunching the app for each attempt.

Not ported: the CLI (`init`, `doctor`, `explore`, `bug-bash`), the MCP server, the web and desktop engines, the
JUnit, CTRF, HTML, and GitHub reporters, telemetry, and OAuth subscription login. Results go to `.e2e/report.json`
and to the console, one line per step (`[e2e] ✓ agent.act ...`).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Parts of this package (the agent policy and prompt
text, the screen format, and the API shape) are derived from [`e2e`](https://github.com/e2e-inc/e2e), Copyright 2026
TesterArmy, Inc., licensed under the Apache License 2.0.
