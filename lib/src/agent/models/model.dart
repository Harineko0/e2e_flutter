/// The language-model seam. The npm package takes any AI SDK model
/// instance; this port defines the same seam as [LanguageModel], with
/// providers for OpenAI-compatible, Anthropic, and Google Gemini APIs.
library;

import 'dart:convert';
import 'dart:typed_data';

/// One part of a message.
sealed class ContentPart {
  const ContentPart();
}

final class TextPart extends ContentPart {
  const TextPart(this.text);
  final String text;
}

/// An image the model sees; [data] is encoded as [mediaType].
final class ImagePart extends ContentPart {
  const ImagePart(this.data, {this.mediaType = 'image/png'});
  final Uint8List data;
  final String mediaType;
  String get base64Data => base64Encode(data);
}

/// A tool the assistant asked to run.
final class ToolCallPart extends ContentPart {
  const ToolCallPart({required this.id, required this.name, required this.input, this.providerData = const {}});
  final String id;
  final String name;
  final Map<String, Object?> input;

  /// Opaque fields the provider needs echoed back with the call, such as
  /// Gemini's `thoughtSignature`.
  final Map<String, Object?> providerData;
}

/// What a tool returned to the assistant.
final class ToolResultPart extends ContentPart {
  const ToolResultPart({required this.id, required this.name, required this.text, this.image});
  final String id;
  final String name;
  final String text;
  final ImagePart? image;
}

enum MessageRole { user, assistant, tool }

final class ModelMessage {
  const ModelMessage(this.role, this.content);
  ModelMessage.user(String text) : this(MessageRole.user, [TextPart(text)]);
  ModelMessage.assistant(String text) : this(MessageRole.assistant, [TextPart(text)]);

  final MessageRole role;
  final List<ContentPart> content;

  String get text => content.whereType<TextPart>().map((p) => p.text).join('\n');
  List<ToolCallPart> get toolCalls => content.whereType<ToolCallPart>().toList();
}

/// A function the model may call.
final class ModelTool {
  const ModelTool({required this.name, required this.description, required this.inputSchema});
  final String name;
  final String description;
  final Map<String, Object?> inputSchema;
}

/// How the model must pick a tool.
sealed class ToolChoice {
  const ToolChoice();
  static const auto = _Auto();
  static const required = _Required();
  static ToolChoice tool(String name) => _Named(name);
}

final class _Auto extends ToolChoice {
  const _Auto();
}

final class _Required extends ToolChoice {
  const _Required();
}

final class _Named extends ToolChoice {
  const _Named(this.name);
  final String name;
}

extension ToolChoiceKind on ToolChoice {
  bool get isAuto => this is _Auto;
  bool get isRequired => this is _Required;
  String? get toolName => switch (this) {
    _Named(:final name) => name,
    _ => null,
  };
}

final class ModelUsage {
  const ModelUsage({this.inputTokens = 0, this.outputTokens = 0, this.cachedInputTokens = 0, this.reasoningTokens = 0});
  final int inputTokens;
  final int outputTokens;
  final int cachedInputTokens;

  /// Tokens the model spent thinking, where the provider reports them.
  final int reasoningTokens;
  ModelUsage operator +(ModelUsage other) => ModelUsage(
    inputTokens: inputTokens + other.inputTokens,
    outputTokens: outputTokens + other.outputTokens,
    cachedInputTokens: cachedInputTokens + other.cachedInputTokens,
    reasoningTokens: reasoningTokens + other.reasoningTokens,
  );
}

final class ModelRequest {
  const ModelRequest({
    required this.system,
    required this.messages,
    this.tools = const [],
    this.toolChoice = ToolChoice.auto,
    this.jsonResponse = false,
    this.responseSchema,
    this.maxOutputTokens = 4096,
    this.temperature,
    this.providerOptions = const {},
  });

  final String system;
  final List<ModelMessage> messages;
  final List<ModelTool> tools;
  final ToolChoice toolChoice;

  /// Ask for one JSON object as the reply.
  final bool jsonResponse;

  /// The reply's JSON Schema, where the provider can enforce one.
  final Map<String, Object?>? responseSchema;
  final int maxOutputTokens;
  final double? temperature;

  /// Options merged into the provider's request body, keyed by provider.
  final Map<String, Map<String, Object?>> providerOptions;
}

final class ModelResponse {
  const ModelResponse({
    this.text = '',
    this.toolCalls = const [],
    this.usage = const ModelUsage(),
    this.finishReason = 'stop',
  });
  final String text;
  final List<ToolCallPart> toolCalls;
  final ModelUsage usage;
  final String finishReason;

  ModelMessage toMessage() => ModelMessage(MessageRole.assistant, [if (text.isNotEmpty) TextPart(text), ...toolCalls]);
}

/// A model provider failure; [status] is the HTTP status when there was one.
final class ModelException implements Exception {
  ModelException(this.message, {this.status, this.refused = false, this.overflow = false});
  final String message;
  final int? status;
  final bool refused;
  final bool overflow;
  @override
  String toString() => 'ModelException(${status ?? '-'}): $message';
}

/// A live language model. Implement it to bring any provider.
abstract class LanguageModel {
  /// Provider id, recorded per step.
  String get provider;

  /// Model id, recorded per step.
  String get modelId;

  Future<ModelResponse> generate(ModelRequest request);

  @override
  String toString() => '$provider/$modelId';
}
