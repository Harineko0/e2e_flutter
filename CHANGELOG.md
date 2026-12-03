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
