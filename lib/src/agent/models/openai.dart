import 'package:http/http.dart' as http;

import 'http_model.dart';
import 'model.dart';

/// An OpenAI Chat Completions model, or any server that speaks the same API
/// (OpenRouter, Groq, Together, vLLM, Ollama, LM Studio, Azure OpenAI with a
/// custom [baseUrl]).
class OpenAIChatModel extends HttpLanguageModel {
  OpenAIChatModel(
    this.modelId, {
    required this.apiKey,
    Uri? baseUrl,
    this.provider = 'openai',
    this.organization,
    super.client,
    super.headers,
    super.stallTimeout,
  }) : baseUrl = baseUrl ?? Uri.parse('https://api.openai.com/v1');

  @override
  final String modelId;
  @override
  final String provider;
  final String apiKey;
  final Uri baseUrl;
  final String? organization;

  @override
  Future<ModelResponse> generate(ModelRequest request) async {
    final messages = <Map<String, Object?>>[
      {'role': 'system', 'content': request.system},
    ];
    for (final message in request.messages) {
      switch (message.role) {
        case MessageRole.user:
          messages.add({'role': 'user', 'content': _userContent(message.content)});
        case MessageRole.assistant:
          final calls = message.toolCalls;
          messages.add({
            'role': 'assistant',
            'content': message.text.isEmpty ? null : message.text,
            if (calls.isNotEmpty)
              'tool_calls': [
                for (final call in calls)
                  {
                    'id': call.id,
                    'type': 'function',
                    'function': {'name': call.name, 'arguments': _json(call.input)},
                  },
              ],
          });
        case MessageRole.tool:
          final images = <ImagePart>[];
          for (final part in message.content.whereType<ToolResultPart>()) {
            messages.add({'role': 'tool', 'tool_call_id': part.id, 'content': part.text});
            if (part.image != null) images.add(part.image!);
          }
          // Chat Completions tool messages carry text only; the screenshot
          // follows in a user message.
          if (images.isNotEmpty) {
            messages.add({
              'role': 'user',
              'content': [
                {'type': 'text', 'text': 'Screenshot attached by the last tool result.'},
                for (final image in images) _imageContent(image),
              ],
            });
          }
      }
    }
    final body = <String, Object?>{
      'model': modelId,
      'messages': messages,
      'max_completion_tokens': request.maxOutputTokens,
      if (request.temperature != null) 'temperature': request.temperature,
      if (request.tools.isNotEmpty) ...{
        'tools': [
          for (final tool in request.tools)
            {
              'type': 'function',
              'function': {'name': tool.name, 'description': tool.description, 'parameters': tool.inputSchema},
            },
        ],
        'tool_choice': request.toolChoice.isAuto
            ? 'auto'
            : request.toolChoice.isRequired
            ? 'required'
            : {
                'type': 'function',
                'function': {'name': request.toolChoice.toolName},
              },
      },
      if (request.jsonResponse && request.tools.isEmpty) 'response_format': {'type': 'json_object'},
    };
    final json = await postJson(
      baseUrl.replace(path: '${baseUrl.path}/chat/completions'.replaceAll('//', '/')),
      mergeOptions(body, request.providerOptions[provider] ?? request.providerOptions['openai']),
      {'authorization': 'Bearer $apiKey', 'openai-organization': ?organization},
    );
    final choices = json['choices'];
    if (choices is! List || choices.isEmpty) throw ModelException('$provider/$modelId: no choices in response');
    final choice = (choices.first as Map).cast<String, Object?>();
    final message = (choice['message'] as Map?)?.cast<String, Object?>() ?? const {};
    final refusal = message['refusal'];
    if (refusal is String && refusal.isNotEmpty) throw ModelException(refusal, refused: true);
    final calls = <ToolCallPart>[];
    final rawCalls = message['tool_calls'];
    if (rawCalls is List) {
      for (final raw in rawCalls.cast<Map>()) {
        final function = (raw['function'] as Map?)?.cast<String, Object?>() ?? const {};
        calls.add(
          ToolCallPart(
            id: raw['id'] as String? ?? 'call_${calls.length}',
            name: function['name'] as String? ?? '',
            input: decodeArguments(function['arguments']),
          ),
        );
      }
    }
    final usage = (json['usage'] as Map?)?.cast<String, Object?>() ?? const {};
    final details = (usage['prompt_tokens_details'] as Map?)?.cast<String, Object?>() ?? const {};
    return ModelResponse(
      text: _content(message['content']),
      toolCalls: calls,
      finishReason: choice['finish_reason'] as String? ?? 'stop',
      usage: ModelUsage(
        inputTokens: (usage['prompt_tokens'] as num?)?.toInt() ?? 0,
        outputTokens: (usage['completion_tokens'] as num?)?.toInt() ?? 0,
        cachedInputTokens: (details['cached_tokens'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  static Object _userContent(List<ContentPart> parts) {
    if (parts.every((p) => p is TextPart)) return parts.cast<TextPart>().map((p) => p.text).join('\n');
    return [
      for (final part in parts)
        switch (part) {
          TextPart(:final text) => {'type': 'text', 'text': text},
          ImagePart() => _imageContent(part),
          _ => {'type': 'text', 'text': ''},
        },
    ];
  }

  static Map<String, Object?> _imageContent(ImagePart image) => {
    'type': 'image_url',
    'image_url': {'url': 'data:${image.mediaType};base64,${image.base64Data}'},
  };

  static String _content(Object? content) {
    if (content is String) return content;
    if (content is List) {
      return content.whereType<Map>().map((p) => p['text']).whereType<String>().join('\n');
    }
    return '';
  }
}

String _json(Map<String, Object?> value) => jsonEncodeSafe(value);

/// Creates an OpenAI model: `openai('gpt-5.5-mini', apiKey: ...)`.
OpenAIChatModel openai(String modelId, {required String apiKey, Uri? baseUrl, http.Client? client}) =>
    OpenAIChatModel(modelId, apiKey: apiKey, baseUrl: baseUrl, client: client);

/// Any OpenAI-compatible server: `openaiCompatible('llama3.3', baseUrl: Uri.parse('http://10.0.2.2:11434/v1'))`.
OpenAIChatModel openaiCompatible(
  String modelId, {
  required Uri baseUrl,
  String apiKey = '',
  String provider = 'openai-compatible',
  Map<String, String> headers = const {},
  http.Client? client,
}) => OpenAIChatModel(modelId, apiKey: apiKey, baseUrl: baseUrl, provider: provider, headers: headers, client: client);

/// OpenRouter: `openrouter('anthropic/claude-sonnet-5.5', apiKey: ...)`.
OpenAIChatModel openrouter(String modelId, {required String apiKey, http.Client? client}) => OpenAIChatModel(
  modelId,
  apiKey: apiKey,
  baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
  provider: 'openrouter',
  client: client,
);
