/// Agentic end-to-end testing for Flutter apps on Android and iOS: a Dart
/// port of the npm package `e2e`.
///
/// ```dart
/// import 'package:e2e_flutter/e2e_flutter.dart';
///
/// void main() {
///   useConfig(config);
///
///   test('a member upgrades to Pro', (f) async {
///     final Fixtures(:app, :agent, :screen) = f;
///     await app.open('/settings/billing');
///     await agent.act('upgrade the workspace to the Pro plan');
///     await agent.assertThat('the invoice preview shows a prorated amount');
///     await expect(screen.getByRole('status')).toContainText('Pro');
///   });
/// }
/// ```
library;

export 'src/agent/agent.dart' show ActResult, Agent, ActionEvent, ActionHook, BeforeActionEvent, BeforeActionHook;
export 'src/agent/models/anthropic.dart' show AnthropicModel, anthropic;
export 'src/agent/models/google.dart' show GoogleModel, google, vertex;
export 'src/agent/models/model.dart';
export 'src/agent/models/openai.dart' show OpenAIChatModel, openai, openaiCompatible, openrouter;
export 'src/agent/tool.dart';
export 'src/cache/recorder.dart' show StepCacheInfo;
export 'src/cache/store.dart';
export 'src/config.dart';
export 'src/engine/node.dart' show Observation, Pixels, SemanticNode, InputPurpose, roles;
export 'src/errors.dart';
export 'src/expect/expect.dart' show Expect, Expectation, PollExpectation, AsymmetricMatcher, expect;
export 'src/locator/locator.dart' show Locator, Screen, ScreenPoint, ScrollDirection, Momentum;
export 'src/request.dart';
export 'src/runner/app.dart';
export 'src/runner/fixtures.dart' show Fixture, FixtureFn, FixtureScope, Fixtures, TestInfo;
export 'src/runner/registry.dart'
    show DescribeApi, HookFn, TestApi, TestFn, afterAll, afterEach, beforeAll, beforeEach, describe, test;
export 'src/schema.dart';
export 'src/secrets.dart'
    show
        Credential,
        CredentialConfig,
        Credentials,
        Secret,
        SecretPurpose,
        SecretProvider,
        Secrets,
        Unique,
        credentials,
        secrets,
        unique,
        isUnique;
