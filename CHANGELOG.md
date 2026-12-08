## 0.2.0

- Add optional `Agent.act(verify: ...)` so tests can check the actions taken or the resulting app state
  before accepting a model verdict, an executor verdict, or a complete replay.
- Rejected verification fails the step without writing a recording or reporting a cache hit. An existing
  recording keeps its cache key and goes through the current verification on replay.
- Step reports measure elapsed wall time, including time spent waiting for the model.

## 0.1.0

First release: a Dart port of the `agent` of the npm package [`e2e`](https://www.npmjs.com/package/e2e) 0.25.0,
for Flutter apps on Android and iOS.

- `Agent(tester, config)`: an LLM agent bound to the `WidgetTester` of a `testWidgets` test. The test runner, the
  app launch, finders, and `expect` stay `flutter_test`'s, so the agent fits into existing tests.
- `agent.act`, `agent.assertThat` (with `explore` and `vision`), `agent.waitFor`, and `agent.extract`, using the npm
  package's agent policy, prompts, tool set, loop guards, and judgment protocol.
- `E2EConfig` with named agents, the replay cache, `secrets`, `credentials`, and `unique()`.
- The replay cache, kept in `.e2e/cache/entries.json` and synced from devices by `e2eDriver()`.
- Model providers: Anthropic, OpenAI, Gemini API, Gemini on Vertex AI, OpenRouter, and OpenAI-compatible servers.
- `--dart-define=E2E_DEBUG=true` prints the time and tokens of every model call and the time of every action.
