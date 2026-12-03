import 'dart:convert';

import 'package:e2e_flutter/e2e_flutter.dart';

/// A model whose replies a test writes: each call gets the request and
/// returns the response.
class ScriptedModel extends LanguageModel {
  ScriptedModel(this.reply);

  final ModelResponse Function(ModelRequest request, int call) reply;
  final List<ModelRequest> requests = [];

  @override
  String get provider => 'scripted';
  @override
  String get modelId => 'scripted-1';

  @override
  Future<ModelResponse> generate(ModelRequest request) async {
    requests.add(request);
    return reply(request, requests.length);
  }
}

/// Every text the model has been shown in [request], tool results included.
String transcriptOf(ModelRequest request) => [
  for (final message in request.messages)
    for (final part in message.content)
      switch (part) {
        TextPart(:final text) => text,
        ToolResultPart(:final text) => text,
        _ => '',
      },
].join('\n');

/// The id of the first node line matching [pattern] (`textbox "New todo"`).
String nodeId(String screen, String pattern) {
  final line = screen
      .split('\n')
      .firstWhere(
        (l) => l.contains(pattern),
        orElse: () => throw StateError('no line with $pattern in:\n$screen'),
      );
  return RegExp(r'#(n\d+)').firstMatch(line)!.group(1)!;
}

ToolCallPart call(String name, Map<String, Object?> input, [int index = 0]) =>
    ToolCallPart(id: 'call_${name}_$index', name: name, input: input);

ModelResponse tools(List<ToolCallPart> calls) =>
    ModelResponse(toolCalls: calls);

ModelResponse json(Map<String, Object?> value) =>
    ModelResponse(text: jsonEncode(value));

/// A model a test swaps per test: `scripted.current = ScriptedModel(...)`.
class SwitchModel extends LanguageModel {
  LanguageModel? current;

  @override
  String get provider => 'switch';
  @override
  String get modelId => current?.modelId ?? 'none';

  @override
  Future<ModelResponse> generate(ModelRequest request) =>
      current!.generate(request);
}
