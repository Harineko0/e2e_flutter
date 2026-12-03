## 0.1.0

First release: a Dart port of the npm package [`e2e`](https://www.npmjs.com/package/e2e) 0.25.0 for Flutter apps
on Android and iOS.

- `test`, `describe`, hooks, `test.extend` fixtures, `test.each`, `skip` / `fixme` / `fail` / `slow`, retries, tags.
- `agent.act`, `agent.assertThat` (with `explore` and `vision`), `agent.waitFor`, and `agent.extract`, using the npm
  package's agent policy, prompts, tool set, loop guards, and judgment protocol.
- `screen` locators (`getByRole`, `getByLabel`, `getByText`, `getByPlaceholder`, `getByDisplayValue`,
  `getByTestId`) with their actions and reads, read from the Flutter semantics tree.
- `expect` with locator matchers, value matchers, asymmetric matchers, `expect.poll`, `expect.soft`, and `toPass`.
- `app`, `device`, and `request` fixtures; `secrets`, `credentials`, and `unique()`.
- The replay cache, kept in `.e2e/cache/entries.json` and synced from devices by `e2eDriver()`.
- Model providers: Anthropic, OpenAI, Gemini API, Gemini on Vertex AI, OpenRouter, and OpenAI-compatible servers.
- `--dart-define=E2E_DEBUG=true` prints the time and tokens of every model call and the time of every action.
