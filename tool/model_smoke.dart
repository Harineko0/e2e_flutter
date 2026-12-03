// Smoke test of a provider's tool calling and JSON replies:
//   dart run tool/model_smoke.dart vertex gemini-3.5-flash
import 'dart:io';

import 'package:e2e_flutter/src/agent/models/google.dart';
import 'package:e2e_flutter/src/agent/models/model.dart';

Future<void> main(List<String> args) async {
  final model = args[0] == 'vertex'
      ? vertex(args[1], apiKey: Platform.environment['VERTEX_API_KEY']!)
      : google(args[1], apiKey: Platform.environment['GEMINI_API_KEY']!);
  const tool = ModelTool(
    name: 'tap',
    description: 'Tap one node',
    inputSchema: {
      'type': 'object',
      'properties': {
        'target': {'type': 'string'},
      },
      'required': ['target'],
      'additionalProperties': false,
    },
  );
  final screen = ModelMessage.user('Screen:\n#n4 button "Add"\n#n5 button "Save"\nStep: tap Save');
  final first = await model.generate(
    ModelRequest(
      system: 'You drive an app. Reply with tool calls only.',
      messages: [screen],
      tools: [tool],
      toolChoice: ToolChoice.required,
    ),
  );
  print(
    'tool calls: ${first.toolCalls.map((c) => '${c.name}${c.input}').toList()} (in=${first.usage.inputTokens} out=${first.usage.outputTokens})',
  );
  final second = await model.generate(
    ModelRequest(
      system: 'You drive an app.',
      messages: [
        screen,
        first.toMessage(),
        ModelMessage(MessageRole.tool, [
          ToolResultPart(
            id: first.toolCalls.first.id,
            name: 'tap',
            text: 'Tapped #n5. Changes: added #n9 text "Saved"',
          ),
        ]),
      ],
      tools: [tool],
    ),
  );
  print('after tool result: "${second.text.trim()}" calls=${second.toolCalls.length}');
  final judgment = await model.generate(
    ModelRequest(
      system: 'Judge.',
      messages: [
        ModelMessage.user(
          'Respond with {"verdict": "holds"|"fails", "explanation": string}. Instruction: a Save button is shown. Observation: #n5 button "Save"',
        ),
      ],
      jsonResponse: true,
    ),
  );
  print('json: ${judgment.text}');
}
