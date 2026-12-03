/// Project tools (`defineTool`) and custom step executors.
library;

import 'dart:async';

import '../engine/node.dart';
import '../errors.dart';
import '../schema.dart';

/// What a project tool's `execute` gets besides its input.
abstract interface class ToolContext {
  /// The platform the attempt runs on: `ios` or `android`.
  String get platform;

  /// A fresh, redacted observation. Read-only tools only.
  Future<Observation> observe({bool pixels = false});

  /// The screen as the agent reads it.
  Future<String> tree();
}

/// A tool from [defineTool], offered to the agent beside the built-in set.
final class AgentTool {
  const AgentTool._({
    required this.description,
    required this.inputSchema,
    required this.execute,
    required this.mutates,
    this.platforms,
  });

  final String description;
  final ObjectSchema inputSchema;
  final FutureOr<Object?> Function(Map<String, Object?> input, ToolContext context) execute;

  /// Whether the tool changes app state: it spends an action from the budget
  /// and is not offered to assertions.
  final bool mutates;

  /// Platforms the tool is offered on; all when null.
  final List<String>? platforms;

  bool appliesTo(String platform) => platforms == null || platforms!.contains(platform);
}

/// Defines a project tool.
///
/// ```dart
/// final seedTodos = defineTool(
///   description: 'Create todos through the API',
///   inputSchema: z.object({'titles': z.array(z.string())}),
///   mutates: true,
///   execute: (input, context) async => api.createTodos(input['titles']),
/// );
/// ```
AgentTool defineTool({
  required String description,
  ObjectSchema? inputSchema,
  required FutureOr<Object?> Function(Map<String, Object?> input, ToolContext context) execute,
  bool mutates = false,
  List<String>? platforms,
}) {
  if (description.trim().isEmpty) throw TestError(TestErrorCode.invalidArgument, 'defineTool needs a description');
  return AgentTool._(
    description: description,
    inputSchema: inputSchema ?? z.object({}),
    execute: execute,
    mutates: mutates,
    platforms: platforms,
  );
}

/// The kind of one agent step.
enum StepKind { act, assertion, waitFor, extract }

/// One agent step as an executor receives it.
final class ExecutorStep {
  const ExecutorStep({required this.kind, required this.instruction, this.params, this.vision = false});
  final StepKind kind;
  final String instruction;
  final Map<String, Object?>? params;
  final Object vision;
}

/// The verdict an executor returns.
final class StepVerdict {
  const StepVerdict({required this.status, required this.summary, this.errorCode});
  final StepVerdictStatus status;
  final String summary;
  final String? errorCode;
}

/// What a custom executor drives the app with: node actions by id, budgets enforced.
abstract interface class ExecutorActions {
  Future<void> tap(String id);
  Future<void> doubleTap(String id);
  Future<void> longPress(String id);
  Future<void> type(String id, String value);
  Future<void> press(String key, {String? id});
  Future<void> scroll(ScrollDirectionName direction, {String? id});
  Future<void> scrollTo(String id);
  Future<void> check(String id, {bool checked = true});
  Future<void> back();
  Future<void> dismissKeyboard();
}

typedef ScrollDirectionName = String;

/// The context a [StepExecutor] gets for one step.
abstract interface class StepExecutorContext {
  ExecutorStep get step;
  String get platform;
  Future<Observation> observe({bool pixels = false});
  String render(Observation observation);
  ExecutorActions get actions;
  List<String> get titlePath;
}

/// A custom brain `agent.act()` dispatches to instead of the built-in agent.
abstract interface class StepExecutor {
  Future<StepVerdict> runStep(StepExecutorContext context);
}
