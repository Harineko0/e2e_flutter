/// Agentic end-to-end testing for Flutter apps on Android and iOS: an LLM
/// agent inside your `testWidgets` tests. A Dart port of the npm package
/// `e2e`'s `agent`.
///
/// The test runner, finders, matchers, and the app launch are flutter_test's
/// own; the package adds only [Agent], with the npm package's `act`,
/// `assert` (here [Agent.assertThat]), `waitFor`, and `extract`.
///
/// ```dart
/// import 'package:e2e_flutter/e2e_flutter.dart';
/// import 'package:flutter_test/flutter_test.dart';
/// import 'package:integration_test/integration_test.dart';
/// import 'package:my_app/main.dart' as app;
///
/// final e2e = E2EConfig(
///   agents: {'default': AgentConfig(model: google('gemini-3-flash-preview'))},
/// );
///
/// void main() {
///   IntegrationTestWidgetsFlutterBinding.ensureInitialized();
///
///   testWidgets('a member upgrades to Pro', (tester) async {
///     app.main();
///     await tester.pumpAndSettle();
///     final agent = Agent(tester, e2e);
///     await agent.act('upgrade the workspace to the Pro plan');
///     await agent.assertThat('the invoice preview shows a prorated amount');
///     expect(find.text('Pro'), findsOneWidget);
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
export 'src/runner/attempt.dart' show StepRecord;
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
