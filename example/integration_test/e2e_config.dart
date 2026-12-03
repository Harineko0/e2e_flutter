import 'package:e2e_example/todo_app.dart';
import 'package:e2e_flutter/e2e_flutter.dart';

/// Pass a key at build time: `--dart-define=ANTHROPIC_API_KEY=...`. A device
/// has no environment of the host, so the key travels as a dart-define.
const anthropicKey = String.fromEnvironment('ANTHROPIC_API_KEY');
const geminiKey = String.fromEnvironment('GEMINI_API_KEY');
const vertexKey = String.fromEnvironment('VERTEX_API_KEY');

/// The model the agent tests run with: Gemini on Vertex AI, on the Gemini
/// API, or Claude, whichever key is set.
final LanguageModel? model = vertexKey.isNotEmpty
    ? vertex('gemini-3.5-flash', apiKey: vertexKey, thinkingLevel: 'low')
    : geminiKey.isNotEmpty
    ? google('gemini-3.5-flash', apiKey: geminiKey, thinkingLevel: 'low')
    : anthropicKey.isNotEmpty
    ? anthropic('claude-sonnet-5-5', apiKey: anthropicKey)
    : null;

final config = defineConfig(
  E2EConfig(
    targets: [
      Target(
        name: 'app',
        app: TargetApp(
          builder: () => const TodoApp(),
          bundleId: 'dev.e2e.e2eExample',
        ),
      ),
    ],
    agents: {
      if (model != null)
        'default': AgentConfig(
          model: model,
          context:
              'A todo list. "Add" creates a todo from the "New todo" field; '
              'the All / Open / Done chips filter the list.',
        ),
    },
  ),
);
