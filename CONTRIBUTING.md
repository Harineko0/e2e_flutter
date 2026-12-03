# Contributing to e2e_flutter

Thanks for helping. Bug reports, fixes, and features are all welcome. For a larger change, open an issue first, so
we can agree on the approach before you write it.

## What this project is

`e2e_flutter` is a port of the npm package [`e2e`](https://github.com/e2e-inc/e2e) to Dart, for Flutter apps on
Android and iOS. Two rules follow from that:

- **Keep parity.** When `e2e` has an API, a prompt, or a behavior, match it: the same names, the same error codes,
  the same agent policy text. Port the npm behavior rather than inventing a new one.
- **Document every difference.** When Flutter or Dart forces a change (for example `agent.assertThat` for
  `agent.assert`), add it to "Differences from `e2e`" in both `README.md` and `README.ja.md`.

Code derived from `e2e` is under the Apache License 2.0. Keep the attribution in `NOTICE` when you move such code.

## Setup

You need Flutter 3.35 or later. For device tests, also an Android emulator or an iOS simulator.

```bash
git clone https://github.com/Harineko0/e2e_flutter.git
cd e2e_flutter
flutter pub get
```

## Checks

Run all three before you open a pull request. CI runs the same ones.

```bash
dart format --set-exit-if-changed .
flutter analyze
flutter test
```

`flutter test` runs the host tests in `test/`. They drive a sample app with the real engine and a scripted model, so
they need no device and no API key. Add a host test with every change to the runner, the locators, `expect`, or the
agent loop. `test/support/scripted_model.dart` makes a model whose replies a test writes.

## Device tests

A change to the engine, text input, gestures, or the HTTP transport needs a run on a device, Android and iOS if you
can. Work from `example/`:

```bash
cd example

# No API key: the agent loop and the replay cache with a scripted model
flutter test integration_test/offline_agent_test.dart -d <device>

# A real model, for example Gemini on Vertex AI
flutter test integration_test/todo_e2e_test.dart -d <device> \
  --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY --dart-define=E2E_DEBUG=true
```

Say in the pull request which devices and models you ran.

## Secrets

Never commit an API key. Keep keys in a `.env` file at the repository root (it is ignored) and pass them with
`--dart-define`. `tool/model_smoke.dart` checks a provider's tool calling from the host:

```bash
set -a; . ./.env; set +a
dart run tool/model_smoke.dart vertex gemini-3.5-flash
```

## Style

- `dart format` with the 120-column page width from `analysis_options.yaml`.
- A public member gets a doc comment saying what it does and anything surprising about it.
- Errors a test can meet are `AgentError` or `TestError` with a code from `lib/src/errors.dart`, so a failure says
  what went wrong in the same terms as the npm package.

## Pull requests

- One topic per pull request, with a description of what changed and why.
- Add an entry under a new "Unreleased" heading in `CHANGELOG.md` for any change a user would notice.
- Keep the README tables in step with the API.

## Releasing (maintainers)

1. Set the version in `pubspec.yaml`, and rename "Unreleased" in `CHANGELOG.md` to that version.
2. Run the checks above and `dart pub publish --dry-run`.
3. Commit, tag `vX.Y.Z`, push, then `dart pub publish`.

## Reporting a vulnerability

Don't open a public issue for a security problem, such as a way a secret could reach a model or a log. Report it
privately through GitHub's "Report a vulnerability" on the repository's Security tab.
