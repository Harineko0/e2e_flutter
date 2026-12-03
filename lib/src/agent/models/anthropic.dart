import 'package:http/http.dart' as http;

import 'http_model.dart';
import 'model.dart';

/// An Anthropic Messages API model.
class AnthropicModel extends HttpLanguageModel {
  AnthropicModel(
    this.modelId, {
    required this.apiKey,
    Uri? baseUrl,
    this.version = '2023-06-01',
    this.promptCaching = true,
    super.client,
    super.headers,
    super.stallTimeout,
  }) : baseUrl = baseUrl ?? Uri.parse('https://api.anthropic.com/v1');

  @override
  final String modelId;
  @override
  String get provider => 'anthropic';
  final String apiKey;
  final Uri baseUrl;
  final String version;

  /// Marks the system prompt and tools as a cacheable prefix.
  final bool promptCaching;

  @override
  Future<ModelResponse> generate(ModelRequest request) async {
    final messages = <Map<String, Object?>>[];
    void add(String role, List<Map<String, Object?>> blocks) {
      if (blocks.isEmpty) return;
      // The API wants alternating roles: merge into the previous turn.
      if (messages.isNotEmpty && messages.last['role'] == role) {
        (messages.last['content'] as List).addAll(blocks);
      } else {
        messages.add({
          'role': role,
          'content': [...blocks],
        });
      }
    }

    for (final message in request.messages) {
      switch (message.role) {
        case MessageRole.user:
          add('user', [for (final part in message.content) ?_block(part)]);
        case MessageRole.assistant:
          add('assistant', [for (final part in message.content) ?_block(part)]);
        case MessageRole.tool:
          add('user', [
            for (final part in message.content.whereType<ToolResultPart>())
              {
                'type': 'tool_result',
                'tool_use_id': part.id,
                'content': [
                  {'type': 'text', 'text': part.text.isEmpty ? '(empty)' : part.text},
                  if (part.image != null) _image(part.image!),
                ],
              },
          ]);
      }
    }
    final tools = [
      for (final (index, tool) in request.tools.indexed)
        {
          'name': tool.name,
          'description': tool.description,
          'input_schema': tool.inputSchema,
          if (promptCaching && index == request.tools.length - 1) 'cache_control': {'type': 'ephemeral'},
        },
    ];
    final body = <String, Object?>{
      'model': modelId,
      'max_tokens': request.maxOutputTokens,
      'system': [
        {
          'type': 'text',
          'text': request.jsonResponse
              ? '${request.system}\n\nReply with one JSON object only: no prose, no code fences.'
              : request.system,
          if (promptCaching) 'cache_control': {'type': 'ephemeral'},
        },
      ],
      'messages': messages,
      if (request.temperature != null) 'temperature': request.temperature,
      if (tools.isNotEmpty) ...{
        'tools': tools,
        'tool_choice': request.toolChoice.isAuto
            ? {'type': 'auto'}
            : request.toolChoice.isRequired
            ? {'type': 'any'}
            : {'type': 'tool', 'name': request.toolChoice.toolName},
      },
    };
    final json = await postJson(
      baseUrl.replace(path: '${baseUrl.path}/messages'.replaceAll('//', '/')),
      mergeOptions(body, request.providerOptions['anthropic']),
      {'x-api-key': apiKey, 'anthropic-version': version},
    );
    final content = (json['content'] as List?)?.cast<Map>() ?? const [];
    final text = StringBuffer();
    final calls = <ToolCallPart>[];
    for (final block in content) {
      switch (block['type']) {
        case 'text':
          text.write(block['text']);
        case 'tool_use':
          calls.add(
            ToolCallPart(
              id: block['id'] as String,
              name: block['name'] as String,
              input: decodeArguments(block['input']),
            ),
          );
      }
    }
    final stop = json['stop_reason'] as String? ?? 'end_turn';
    if (stop == 'refusal') throw ModelException('$modelId refused the request', refused: true);
    final usage = (json['usage'] as Map?)?.cast<String, Object?>() ?? const {};
    final cached = (usage['cache_read_input_tokens'] as num?)?.toInt() ?? 0;
    return ModelResponse(
      text: text.toString(),
      toolCalls: calls,
      finishReason: stop,
      usage: ModelUsage(
        inputTokens:
            ((usage['input_tokens'] as num?)?.toInt() ?? 0) +
            cached +
            ((usage['cache_creation_input_tokens'] as num?)?.toInt() ?? 0),
        outputTokens: (usage['output_tokens'] as num?)?.toInt() ?? 0,
        cachedInputTokens: cached,
      ),
    );
  }

  static Map<String, Object?>? _block(ContentPart part) => switch (part) {
    TextPart(:final text) when text.isNotEmpty => {'type': 'text', 'text': text},
    TextPart() => null,
    ImagePart() => _image(part),
    ToolCallPart(:final id, :final name, :final input) => {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
    ToolResultPart() => null,
  };

  static Map<String, Object?> _image(ImagePart image) => {
    'type': 'image',
    'source': {'type': 'base64', 'media_type': image.mediaType, 'data': image.base64Data},
  };
}

/// Creates an Anthropic model: `anthropic('claude-sonnet-5-5', apiKey: ...)`.
AnthropicModel anthropic(String modelId, {required String apiKey, Uri? baseUrl, http.Client? client}) =>
    AnthropicModel(modelId, apiKey: apiKey, baseUrl: baseUrl, client: client);
