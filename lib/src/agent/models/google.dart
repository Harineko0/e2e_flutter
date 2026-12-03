import 'package:http/http.dart' as http;

import 'http_model.dart';
import 'model.dart';

/// A Google Gemini (Generative Language API) model.
class GoogleModel extends HttpLanguageModel {
  GoogleModel(
    this.modelId, {
    required this.apiKey,
    Uri? baseUrl,
    this.thinkingLevel,
    super.client,
    super.headers,
    super.stallTimeout,
  }) : baseUrl = baseUrl ?? Uri.parse('https://generativelanguage.googleapis.com/v1beta');

  @override
  final String modelId;
  @override
  String get provider => 'google';
  final String apiKey;
  final Uri baseUrl;

  /// Gemini 3's `thinkingConfig.thinkingLevel`: `low` answers an agent turn
  /// sooner; unset, the model's default.
  final String? thinkingLevel;

  @override
  Future<ModelResponse> generate(ModelRequest request) async {
    final contents = <Map<String, Object?>>[];
    void add(String role, List<Map<String, Object?>> parts) {
      if (parts.isEmpty) return;
      if (contents.isNotEmpty && contents.last['role'] == role) {
        (contents.last['parts'] as List).addAll(parts);
      } else {
        contents.add({
          'role': role,
          'parts': [...parts],
        });
      }
    }

    for (final message in request.messages) {
      switch (message.role) {
        case MessageRole.user:
          add('user', [for (final part in message.content) ?_part(part)]);
        case MessageRole.assistant:
          add('model', [for (final part in message.content) ?_part(part)]);
        case MessageRole.tool:
          final parts = <Map<String, Object?>>[];
          for (final result in message.content.whereType<ToolResultPart>()) {
            parts.add({
              'functionResponse': {
                'name': result.name,
                'response': {'result': result.text},
              },
            });
            if (result.image != null) parts.add(_inline(result.image!));
          }
          add('user', parts);
      }
    }
    final body = <String, Object?>{
      'systemInstruction': {
        'parts': [
          {'text': request.system},
        ],
      },
      'contents': contents,
      'generationConfig': {
        'maxOutputTokens': request.maxOutputTokens,
        if (request.temperature != null) 'temperature': request.temperature,
        if (thinkingLevel != null) 'thinkingConfig': {'thinkingLevel': thinkingLevel},
        if (request.jsonResponse && request.tools.isEmpty) 'responseMimeType': 'application/json',
      },
      if (request.tools.isNotEmpty) ...{
        'tools': [
          {
            'functionDeclarations': [
              for (final tool in request.tools)
                {'name': tool.name, 'description': tool.description, 'parameters': _clean(tool.inputSchema)},
            ],
          },
        ],
        'toolConfig': {
          'functionCallingConfig': request.toolChoice.isAuto
              ? {'mode': 'AUTO'}
              : request.toolChoice.isRequired
              ? {'mode': 'ANY'}
              : {
                  'mode': 'ANY',
                  'allowedFunctionNames': [request.toolChoice.toolName],
                },
        },
      },
    };
    final url = baseUrl.replace(path: '${baseUrl.path}/models/$modelId:generateContent'.replaceAll('//', '/'));
    final json = await postJson(url, mergeOptions(body, request.providerOptions['google']), {'x-goog-api-key': apiKey});
    final candidates = (json['candidates'] as List?)?.cast<Map>() ?? const [];
    if (candidates.isEmpty) {
      final feedback = json['promptFeedback'];
      throw ModelException('$modelId returned no candidates: $feedback', refused: feedback != null);
    }
    final candidate = candidates.first;
    final parts = ((candidate['content'] as Map?)?['parts'] as List?)?.cast<Map>() ?? const [];
    final text = StringBuffer();
    final calls = <ToolCallPart>[];
    for (final part in parts) {
      if (part['text'] is String && part['thought'] != true) text.write(part['text']);
      final call = part['functionCall'];
      if (call is Map) {
        final signature = part['thoughtSignature'];
        calls.add(
          ToolCallPart(
            id: 'call_${calls.length}_${DateTime.now().microsecondsSinceEpoch}',
            name: call['name'] as String,
            input: decodeArguments(call['args']),
            providerData: {'thoughtSignature': ?signature},
          ),
        );
      }
    }
    final usage = (json['usageMetadata'] as Map?)?.cast<String, Object?>() ?? const {};
    final reason = candidate['finishReason'] as String? ?? 'STOP';
    if (reason == 'SAFETY' || reason == 'PROHIBITED_CONTENT') {
      throw ModelException('$modelId stopped with $reason', refused: true);
    }
    return ModelResponse(
      text: text.toString(),
      toolCalls: calls,
      finishReason: reason,
      usage: ModelUsage(
        inputTokens: (usage['promptTokenCount'] as num?)?.toInt() ?? 0,
        outputTokens: (usage['candidatesTokenCount'] as num?)?.toInt() ?? 0,
        cachedInputTokens: (usage['cachedContentTokenCount'] as num?)?.toInt() ?? 0,
        reasoningTokens: (usage['thoughtsTokenCount'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  static Map<String, Object?>? _part(ContentPart part) => switch (part) {
    TextPart(:final text) when text.isNotEmpty => {'text': text},
    TextPart() => null,
    ImagePart() => _inline(part),
    ToolCallPart(:final name, :final input, :final providerData) => {
      'functionCall': {'name': name, 'args': input},
      // Gemini 3 rejects a replayed call without the signature it sent.
      'thoughtSignature': ?providerData['thoughtSignature'],
    },
    ToolResultPart() => null,
  };

  static Map<String, Object?> _inline(ImagePart image) => {
    'inlineData': {'mimeType': image.mediaType, 'data': image.base64Data},
  };

  /// Gemini's schema dialect has no `additionalProperties` and no `const`.
  static Object? _clean(Object? schema) {
    if (schema is Map) {
      return {
        for (final MapEntry(:key, :value) in schema.entries)
          if (key != 'additionalProperties' && key != r'$schema')
            if (key == 'const') 'enum': [value] else key as String: _clean(value),
      };
    }
    if (schema is List) return schema.map(_clean).toList();
    return schema;
  }
}

/// Creates a Gemini model: `google('gemini-3-flash', apiKey: ...)`.
GoogleModel google(
  String modelId, {
  required String apiKey,
  Uri? baseUrl,
  String? thinkingLevel,
  http.Client? client,
}) => GoogleModel(modelId, apiKey: apiKey, baseUrl: baseUrl, thinkingLevel: thinkingLevel, client: client);

/// Gemini on Vertex AI with an API key bound to a service account (billed
/// through Google Cloud, so Cloud credits apply): `vertex('gemini-3.5-flash', apiKey: ...)`.
GoogleModel vertex(String modelId, {required String apiKey, String? thinkingLevel, http.Client? client}) => GoogleModel(
  modelId,
  apiKey: apiKey,
  baseUrl: Uri.parse('https://aiplatform.googleapis.com/v1/publishers/google'),
  thinkingLevel: thinkingLevel,
  client: client,
);
