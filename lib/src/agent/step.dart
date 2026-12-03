/// One agent step's session: its screen, budgets, the action grammar the
/// model drives the app with, and the tool loop.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';

import '../cache/recorder.dart';
import '../engine/flutter_engine.dart';
import '../engine/node.dart';
import '../errors.dart';
import 'scroll.dart';
import '../locator/query.dart';
import '../runner/attempt.dart';
import '../schema.dart';
import '../secrets.dart';
import 'models/model.dart';
import 'observation.dart';
import 'prompts.dart';
import 'tool.dart';

/// What a tool hands back to the model.
/// `--dart-define=E2E_DEBUG=true` prints every model call and action with its time.
const e2eDebug = bool.fromEnvironment('E2E_DEBUG');

final class ToolOutput {
  const ToolOutput(this.text, {this.image});
  final String text;
  final Pixels? image;
}

/// One completed action, as `onAction` receives it.
final class ActionEvent {
  const ActionEvent({
    required this.index,
    required this.action,
    required this.summary,
    required this.source,
    this.point,
  });

  /// 1-based position in the step's action budget.
  final int index;

  /// `tap`, `type`, `scroll`, … or `tool:<name>` for a mutating project tool.
  final String action;
  final String summary;

  /// `model` when the agent chose the action, `replay` when the cache replayed it.
  final String source;
  final Offset? point;
}

/// One action about to run, as `onBeforeAction` receives it.
final class BeforeActionEvent {
  const BeforeActionEvent({required this.index, required this.source});
  final int index;
  final String source;
}

typedef ActionHook = FutureOr<void> Function(ActionEvent event);
typedef BeforeActionHook = FutureOr<void> Function(BeforeActionEvent event);

/// A tool of the loop.
final class LoopTool {
  const LoopTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.run,
    this.mutates = false,
    this.waiting = false,
  });
  final String name;
  final String description;
  final ObjectSchema schema;
  final Future<ToolOutput> Function(Map<String, Object?> input) run;
  final bool mutates;

  /// observe/screenshot: counted by the look guard, not the failure guard.
  final bool waiting;

  ModelTool get model => ModelTool(name: name, description: description, inputSchema: schema.toJsonSchema());
}

final class _Verdict {
  const _Verdict(this.status, this.summary, this.errorCode);
  final StepVerdictStatus status;
  final String summary;
  final String? errorCode;
}

/// The outcome of a loop run.
final class LoopOutcome {
  const LoopOutcome({required this.status, required this.summary, this.errorCode, required this.transcript});
  final StepVerdictStatus status;
  final String summary;
  final String? errorCode;
  final String transcript;
}

final class StepSession {
  StepSession({
    required this.attempt,
    required this.kind,
    required this.instruction,
    required this.deadline,
    required this.maxSteps,
    required this.maxModelCalls,
    required this.maxObservationBytes,
    this.params,
    this.onAction,
    this.onBeforeAction,
    this.source = 'model',
  }) : presenter = ScreenPresenter(attempt.vault, maxBytes: maxObservationBytes);

  final Attempt attempt;
  final StepKind kind;
  final String instruction;
  final DateTime deadline;
  final int maxSteps;
  final int maxModelCalls;
  final int maxObservationBytes;
  final Map<String, Object?>? params;
  final ActionHook? onAction;
  final BeforeActionHook? onBeforeAction;
  final ScreenPresenter presenter;

  /// `model` or `replay`: who chose the actions running now.
  String source;

  FlutterEngine get engine => attempt.engine;
  SecretVault get vault => attempt.vault;

  Observation? latest;
  int actions = 0;
  int modelCalls = 0;
  ModelUsage usage = const ModelUsage();

  /// Once the model took a screenshot, every action result carries one.
  bool pixelsMode = false;
  bool _lastActionFailed = false;

  /// The actions this step performed, for the replay cache.
  final List<RecordedAction> recorded = [];

  /// False once the step did something the cache cannot replay.
  bool recordable = true;

  /// The secrets this step may fill with `type_secret`.
  List<Secret> get secrets => [
    if (params != null)
      for (final value in _walk(params!)) ?value is Secret ? value : null,
  ];

  static Iterable<Object?> _walk(Object? value) sync* {
    if (value is Map) {
      for (final v in value.values) {
        yield* _walk(v);
      }
    } else if (value is List) {
      for (final v in value) {
        yield* _walk(v);
      }
    } else {
      yield value;
    }
  }

  Duration get remaining {
    final left = deadline.difference(engine.now());
    return left.isNegative ? Duration.zero : left;
  }

  bool get timedOut => !engine.now().isBefore(deadline);

  Future<Observation> observe({bool pixels = false}) async {
    latest = await engine.observe(pixels: pixels || pixelsMode);
    return latest!;
  }

  /// The node [id] on the latest screen, else on a fresh one.
  Future<SemanticNode> node(String target) async {
    // Models often quote the id as the screen prints it: "#n42".
    final id = target.startsWith('#') ? target.substring(1) : target;
    final current = latest ?? await observe();
    final found = current.nodes[id] ?? (await observe()).nodes[id];
    if (found == null) {
      throw AgentError(
        AgentErrorCode.locatorNotFound,
        'no node #$id on the current screen; use an id the latest screen lists',
      );
    }
    return found;
  }

  Offset pointOf(SemanticNode node) {
    final rect = node.rect;
    if (rect == null) throw AgentError(AgentErrorCode.actionFailed, 'node #${node.id} has no box');
    final clipped = rect.intersect(Offset.zero & engine.viewport);
    return clipped.isEmpty ? rect.center : clipped.center;
  }

  /// Runs one action against the budget: hooks, the action, the look at its
  /// result, and its record for the cache.
  Future<ToolOutput> perform({
    required String done,
    required String attemptLabel,
    required String action,
    required Future<RecordedAction?> Function() run,
    bool expectChange = true,
    Offset? point,
  }) async {
    if (actions >= maxSteps) {
      return const ToolOutput(
        'Refused: the action budget of this step is spent. Call complete_step with your verdict now.',
      );
    }
    final index = actions + 1;
    await onBeforeAction?.call(BeforeActionEvent(index: index, source: source));
    actions = index;
    final keyboardWas = latest?.keyboardVisible ?? false;
    final watch = Stopwatch()..start();
    try {
      final record = await run();
      if (e2eDebug) debugPrint('[e2e]     action $attemptLabel ${watch.elapsedMilliseconds}ms');
      if (record == null) {
        recordable = false;
      } else {
        recorded.add(record);
      }
      _lastActionFailed = false;
    } on AgentError catch (error) {
      _lastActionFailed = true;
      final screen = await _look(expectChange: false, lead: 'Failed: $attemptLabel: ${vault.redact(error.message)}');
      return ToolOutput(
        '${screen.text}\nThe action did not complete; choose another action or conclude.',
        image: screen.image,
      );
    }
    final output = await _look(expectChange: expectChange, lead: done, keyboardWas: keyboardWas);
    await onAction?.call(
      ActionEvent(index: index, action: action, summary: vault.redact(done), source: source, point: point),
    );
    return output;
  }

  Future<ToolOutput> _look({required bool expectChange, required String lead, bool keyboardWas = false}) async {
    final observation = await observe();
    final text = presenter.update(observation, lead: lead, expectChange: expectChange, keyboardWasVisible: keyboardWas);
    return ToolOutput(text, image: pixelsMode ? observation.pixels : null);
  }

  TargetDescriptor _describe(SemanticNode node) =>
      TargetDescriptor.of(node, (latest ?? (throw StateError('no screen'))).root);

  // ------------------------------------------------------------- actions

  Future<ToolOutput> tap(String id) async {
    final target = await node(id);
    return perform(
      done: 'Tapped #$id.',
      attemptLabel: 'tap #$id',
      action: 'tap',
      point: pointOf(target),
      run: () async {
        final descriptor = _describe(target);
        if (target.disabled) throw AgentError(AgentErrorCode.actionFailed, '#$id is disabled');
        await engine.tapAt(pointOf(target));
        return RecordedAction(name: 'tap', target: descriptor, summary: 'tap $descriptor');
      },
    );
  }

  Future<ToolOutput> doubleTap(String id) async {
    final target = await node(id);
    return perform(
      done: 'Double-tapped #$id.',
      attemptLabel: 'double_tap #$id',
      action: 'doubleTap',
      run: () async {
        final descriptor = _describe(target);
        await engine.doubleTapAt(pointOf(target));
        return RecordedAction(name: 'doubleTap', target: descriptor, summary: 'double-tap $descriptor');
      },
    );
  }

  Future<ToolOutput> longPress(String id) async {
    final target = await node(id);
    return perform(
      done: 'Long-pressed #$id.',
      attemptLabel: 'long_press #$id',
      action: 'longPress',
      run: () async {
        final descriptor = _describe(target);
        await engine.longPressAt(pointOf(target));
        return RecordedAction(name: 'longPress', target: descriptor, summary: 'long-press $descriptor');
      },
    );
  }

  Future<ToolOutput> type(String? id, String value, {bool replace = false}) async {
    if (id == null) {
      return perform(
        done: 'Typed into the focused field.',
        attemptLabel: 'type into the focused field',
        action: 'type',
        run: () async {
          await engine.typeText(value, replace: replace);
          return RecordedAction(
            name: 'typeFocused',
            value: slotUniques(value, params),
            checked: replace,
            summary: 'type into the focused field',
          );
        },
      );
    }
    final target = await node(id);
    return perform(
      done: 'Typed into #$id.',
      attemptLabel: 'type #$id',
      action: 'type',
      run: () async {
        if (!target.isTextField) {
          throw AgentError(AgentErrorCode.actionFailed, '#$id is a ${target.role}, not a text field');
        }
        final descriptor = _describe(target);
        await engine.fill(pointOf(target), value);
        return RecordedAction(
          name: 'type',
          target: descriptor,
          value: slotUniques(value, params),
          summary: 'type into $descriptor',
        );
      },
    );
  }

  Future<ToolOutput> typeSecret(String id, String name) async {
    final secret = secrets.where((s) => s.name == name).firstOrNull;
    if (secret == null) {
      return ToolOutput(
        'Refused: "$name" is not a secret of this step. Secrets: ${secrets.map((s) => '"${s.name}"').join(', ')}.',
      );
    }
    final target = await node(id);
    return perform(
      done: 'Filled the secret "$name" into #$id.',
      attemptLabel: 'type_secret #$id',
      action: 'typeSecret',
      run: () async {
        if (!target.isTextField) throw AgentError(AgentErrorCode.policyDenied, '#$id is not a text field');
        if (secret.purpose == SecretPurpose.password && !target.secure) {
          throw AgentError(
            AgentErrorCode.policyDenied,
            'the password "$name" fills only a secure (obscured) field; #$id is not one',
          );
        }
        final descriptor = _describe(target);
        await engine.fill(pointOf(target), await vault.reveal(secret));
        return RecordedAction(
          name: 'typeSecret',
          target: descriptor,
          secret: name,
          summary: 'fill <secret:$name> into $descriptor',
        );
      },
    );
  }

  Future<ToolOutput> press(String? id, String key, int times) async {
    final target = id == null ? null : await node(id);
    final where = id == null ? 'on the focused field' : 'on #$id';
    return perform(
      done: times == 1 ? 'Pressed $key $where.' : 'Pressed $key $times times $where.',
      attemptLabel: 'press $key $where',
      action: 'press',
      expectChange: !_focusOnly.hasMatch(key.trim()),
      run: () async {
        if (target != null && target.states['focused'] != true) await engine.tapAt(pointOf(target));
        for (var i = 0; i < times; i++) {
          await engine.pressKey(key);
        }
        return RecordedAction(
          name: 'press',
          target: target == null ? null : _describe(target),
          key: key,
          value: times == 1 ? null : '$times',
          summary: 'press $key',
        );
      },
    );
  }

  static final _focusOnly = RegExp(
    r'^(?:(?:Shift|Control|Alt|Meta)\+)*(?:Tab|Arrow(?:Left|Right|Up|Down)|Home|End|PageUp|PageDown)$',
    caseSensitive: false,
  );

  Future<ToolOutput> check(String id, bool checked) async {
    final target = await node(id);
    return perform(
      done: '${checked ? 'Checked' : 'Unchecked'} #$id.',
      attemptLabel: 'check #$id',
      action: 'check',
      run: () async {
        final state = target.states['checked'];
        if (state == null) throw AgentError(AgentErrorCode.actionFailed, '#$id has no checked state; tap it instead');
        final descriptor = _describe(target);
        if (state != checked) await engine.tapAt(pointOf(target));
        return RecordedAction(
          name: 'check',
          target: descriptor,
          checked: checked,
          summary: '${checked ? 'check' : 'uncheck'} $descriptor',
        );
      },
    );
  }

  Future<ToolOutput> scroll(String direction, String? id, int times) async {
    final way = ScrollDirection.values.byName(direction);
    final target = id == null ? null : await node(id);
    return perform(
      done: times == 1 ? 'Scrolled $direction.' : 'Scrolled $direction $times screens.',
      attemptLabel: 'scroll $direction${id == null ? '' : ' #$id'}',
      action: 'scroll',
      expectChange: false,
      run: () async {
        final descriptor = target == null ? null : _describe(target);
        for (var i = 0; i < times; i++) {
          await engine.swipe(way, within: target?.rect ?? _mainScrollArea());
        }
        return RecordedAction(
          name: 'scroll',
          target: descriptor,
          direction: direction,
          value: '$times',
          summary: 'scroll $direction',
        );
      },
    );
  }

  Rect? _mainScrollArea() {
    SemanticNode? best;
    for (final node in latest?.root.descendantsAndSelf ?? const <SemanticNode>[]) {
      if (node.visible && node.actions.any((a) => a.startsWith('scroll')) && node.rect != null) {
        if (best == null || node.rect!.width * node.rect!.height > best.rect!.width * best.rect!.height) best = node;
      }
    }
    return best?.rect?.deflate(8);
  }

  Future<ToolOutput> scrollTo({String? id, String? text, String direction = 'down'}) async {
    if (text != null) {
      final list = id == null ? null : await node(id);
      return perform(
        done: 'Scrolled $direction until ${jsonEncode(text)} was in view.',
        attemptLabel: 'scroll_to ${jsonEncode(text)}',
        action: 'scrollUntil',
        expectChange: false,
        run: () async {
          await scrollUntil(
            attempt,
            QueryExpression(kind: QueryKind.text, value: TextPattern(text, exact: false)),
            ScrollDirection.values.byName(direction),
            remaining < const Duration(seconds: 15) ? remaining : const Duration(seconds: 15),
            within: list,
          );
          return RecordedAction(
            name: 'scrollUntil',
            value: text,
            direction: direction,
            summary: 'scroll to ${jsonEncode(text)}',
          );
        },
      );
    }
    if (id == null) {
      throw AgentError(
        AgentErrorCode.actionFailed,
        'scroll_to takes a listed node id as target, a text to reach, or both',
      );
    }
    final target = await node(id);
    return perform(
      done: 'Scrolled into view #$id.',
      attemptLabel: 'scroll_to #$id',
      action: 'scrollTo',
      expectChange: false,
      run: () async {
        final descriptor = _describe(target);
        if (target.visible) {
          return RecordedAction(name: 'scrollTo', target: descriptor, summary: 'scroll to $descriptor');
        }
        if (target.actions.contains('showOnScreen')) {
          await engine.performAction(target, SemanticsAction.showOnScreen);
        } else {
          await scrollUntil(attempt, NodeIdExpression(id), ScrollDirection.down, const Duration(seconds: 10));
        }
        return RecordedAction(name: 'scrollTo', target: descriptor, summary: 'scroll to $descriptor');
      },
    );
  }

  Future<ToolOutput> back() => perform(
    done: 'Navigated back.',
    attemptLabel: 'back',
    action: 'back',
    run: () async {
      await engine.back();
      return const RecordedAction(name: 'back', summary: 'back');
    },
  );

  Future<ToolOutput> dismissKeyboard() => perform(
    done: 'Dismissed the keyboard.',
    attemptLabel: 'dismiss_keyboard',
    action: 'dismissKeyboard',
    expectChange: false,
    run: () async {
      await engine.dismissKeyboard();
      return const RecordedAction(name: 'dismissKeyboard', summary: 'dismiss the keyboard');
    },
  );

  Future<ToolOutput> drag(String id, String to) async {
    final from = await node(id);
    final target = await node(to);
    return perform(
      done: 'Dragged #$id to #$to.',
      attemptLabel: 'drag #$id to #$to',
      action: 'drag',
      run: () async {
        await engine.dragFrom(pointOf(from), pointOf(target), duration: const Duration(milliseconds: 600));
        return null;
      },
    );
  }

  /// A point in the latest screenshot (logical pixels at scale 1).
  Future<ToolOutput> tapAt(double x, double y) {
    final point = Offset(x, y);
    return perform(
      done: 'Tapped the point ($x, $y).',
      attemptLabel: 'tap_at ($x, $y)',
      action: 'tapAt',
      point: point,
      run: () async {
        if (!(Offset.zero & engine.viewport).contains(point)) {
          throw AgentError(AgentErrorCode.actionFailed, 'the point ($x, $y) is outside the screen');
        }
        await engine.tapAt(point);
        return null;
      },
    );
  }

  Future<ToolOutput> dragAt(double x1, double y1, double x2, double y2) => perform(
    done: 'Dragged from ($x1, $y1) to ($x2, $y2).',
    attemptLabel: 'drag_at',
    action: 'dragAt',
    run: () async {
      await engine.dragFrom(Offset(x1, y1), Offset(x2, y2));
      return null;
    },
  );

  Future<ToolOutput> screenshot() async {
    pixelsMode = true;
    final observation = await observe(pixels: true);
    if (observation.pixels == null) return const ToolOutput('The screen could not be captured.');
    final text = presenter.update(
      observation,
      lead:
          'Screenshot attached (${observation.pixels!.width}x${observation.pixels!.height} pixels, the same coordinates as node boxes).',
      expectChange: false,
    );
    return ToolOutput(text, image: observation.pixels);
  }

  Future<ToolOutput> look() async {
    final observation = await observe();
    return ToolOutput(
      presenter.update(observation, lead: 'Observed.', expectChange: false),
      image: pixelsMode ? observation.pixels : null,
    );
  }

  // ---------------------------------------------------------------- tools

  /// The tools of this step: the whole grammar for `act`, the read-only part
  /// for an exploring assertion, then the project tools that apply.
  Map<String, LoopTool> tools(Map<String, AgentTool> projectTools, {required bool readOnly}) {
    final target = z
        .string()
        .min(1)
        .describe('Node id from any screen in this conversation that is still present, e.g. "n42"');
    final direction = z.enumOf(['up', 'down', 'left', 'right']);
    final tools = <String, LoopTool>{
      'observe': LoopTool(
        name: 'observe',
        waiting: true,
        description:
            "Look at the screen again and get what changed since the screen you last received. Action results already include their changes, so call this only after waiting for something in progress, or to check whether a press that commits something (a save, a submit, a delete) went through; never to re-read another action's result.",
        schema: z.object({}),
        run: (_) => look(),
      ),
      'screenshot': LoopTool(
        name: 'screenshot',
        waiting: true,
        description:
            'Attach a screenshot of the current viewport. Use it when the screen lists too little to act on (a canvas, a map, an image, a game, a system sheet) or contradicts what you expect. From then on every action result carries a fresh screenshot too, so you can see what each action did.',
        schema: z.object({}),
        run: (_) => screenshot(),
      ),
      'scroll': LoopTool(
        name: 'scroll',
        mutates: !readOnly,
        description:
            "Scroll the viewport, or one scrollable node when target is given, by a screen or a few. down shows what is below. The result reports the rows that came into or left the tree. For a row far down a long list, prefer scroll_to with the row's text: it pages until the row shows, as one action.",
        schema: z.object({
          'direction': direction,
          'target': target.optional(),
          'times': z
              .integer()
              .min(1)
              .max(20)
              .optional()
              .describe('How many screens to scroll in this one call, 1 to 20; default 1.'),
        }),
        run: (input) =>
            scroll(input['direction']! as String, input['target'] as String?, (input['times'] as int?) ?? 1),
      ),
      'scroll_to': LoopTool(
        name: 'scroll_to',
        mutates: !readOnly,
        description:
            'Scroll until a node is inside the viewport. With target alone, one listed node the screen shows above or below the fold. With text, a node the screen does not list yet: the list named by target (or the main list) is paged screen by screen until a node reading that text shows, as one action however far. Prefer either to blind scrolling.',
        schema: z.object({
          'target': target.optional(),
          'text': z
              .string()
              .min(1)
              .max(200)
              .optional()
              .describe('The visible text of the node to reach, or a distinctive part of it.'),
          'direction': direction.optional().describe('Which way to page for text; down by default.'),
        }),
        run: (input) => scrollTo(
          id: input['target'] as String?,
          text: input['text'] as String?,
          direction: (input['direction'] as String?) ?? 'down',
        ),
      ),
    };
    if (!readOnly) {
      tools.addAll({
        'tap': LoopTool(
          name: 'tap',
          mutates: true,
          description:
              'Tap one node: the gesture for a button, link, menu item, tab, checkbox, row, or field. The result waits for the effect (a navigation, a route change, a submit) and reports what changed.',
          schema: z.object({'target': target}),
          run: (input) => tap(input['target']! as String),
        ),
        'double_tap': LoopTool(
          name: 'double_tap',
          mutates: true,
          description:
              'Double-tap one node: only for an item that opens or enters editing on the second tap. A button, link, menu item, or field takes tap.',
          schema: z.object({'target': target}),
          run: (input) => doubleTap(input['target']! as String),
        ),
        'long_press': LoopTool(
          name: 'long_press',
          mutates: true,
          description:
              'Press one node and hold: only for a control with a long-press menu or action. Anything else takes tap.',
          schema: z.object({'target': target}),
          run: (input) => longPress(input['target']! as String),
        ),
        'type': LoopTool(
          name: 'type',
          mutates: true,
          description:
              "Type a plain-text value into one input node, or into whatever has focus when target is omitted. With target the value replaces the node's value. Without target the value is inserted at the caret of the focused field; set replace to clear it first. Several fields can be typed in one turn.",
          schema: z.object({
            'target': target.optional(),
            'value': z.string(),
            'replace': z.boolean().optional().describe(
              'Without target: select all and delete before typing; default false.',
            ),
          }),
          run: (input) =>
              type(input['target'] as String?, input['value']! as String, replace: input['replace'] == true),
        ),
        'press': LoopTool(
          name: 'press',
          mutates: true,
          description:
              'Send one key (e.g. "Enter", "Backspace", "Tab", "Escape") to one node, or to whatever has focus when target is omitted. Enter submits the focused text field.',
          schema: z.object({
            'target': target.optional(),
            'key': z.string().min(1).max(64),
            'times': z.integer().min(1).max(20).optional(),
          }),
          run: (input) => press(input['target'] as String?, input['key']! as String, (input['times'] as int?) ?? 1),
        ),
        'check': LoopTool(
          name: 'check',
          mutates: true,
          description:
              'Set a checkbox, switch, or radio to a state: checked true (the default) or false. Unlike tap it never flips a control already in that state, so use it whenever the step names the state to end in.',
          schema: z.object({
            'target': target,
            'checked': z.boolean().optional().describe('The state to end in; default true'),
          }),
          run: (input) => check(input['target']! as String, input['checked'] != false),
        ),
        'drag': LoopTool(
          name: 'drag',
          mutates: true,
          description:
              'Drag one node and drop it on another: reorder a list, move a card to a column. The result reports what moved.',
          schema: z.object({'target': target, 'to': target.describe('Node id of the drop target')}),
          run: (input) => drag(input['target']! as String, input['to']! as String),
        ),
        'back': LoopTool(
          name: 'back',
          mutates: true,
          description: 'Go back one step: the in-app back. The result shows the screen you return to.',
          schema: z.object({}),
          run: (_) => back(),
        ),
        'dismiss_keyboard': LoopTool(
          name: 'dismiss_keyboard',
          mutates: true,
          description: 'Hide the on-screen keyboard when it covers what you need to reach.',
          schema: z.object({}),
          run: (_) => dismissKeyboard(),
        ),
        'tap_at': LoopTool(
          name: 'tap_at',
          mutates: true,
          description:
              'Tap a point in the latest screenshot, given as pixel coordinates in that image (x from the left edge, y from the top edge). Aim for the center of the target. Only for a target the screen does not list.',
          schema: z.object({'x': z.number(), 'y': z.number()}),
          run: (input) => tapAt((input['x']! as num).toDouble(), (input['y']! as num).toDouble()),
        ),
        'drag_at': LoopTool(
          name: 'drag_at',
          mutates: true,
          description:
              'Drag from one point in the latest screenshot to another, for a drag the screen does not list: a shape on a canvas, a pin on a map. Both points are pixel coordinates in that image.',
          schema: z.object({'fromX': z.number(), 'fromY': z.number(), 'toX': z.number(), 'toY': z.number()}),
          run: (input) => dragAt(
            (input['fromX']! as num).toDouble(),
            (input['fromY']! as num).toDouble(),
            (input['toX']! as num).toDouble(),
            (input['toY']! as num).toDouble(),
          ),
        ),
      });
      if (secrets.isNotEmpty) {
        tools['type_secret'] = LoopTool(
          name: 'type_secret',
          mutates: true,
          description:
              'Fill one declared secret into an input by its name; the plaintext never passes through you. A password fills only a password field; a generic-secret fills any editable input.',
          schema: z.object({'target': target, 'name': z.string().min(1)}),
          run: (input) => typeSecret(input['target']! as String, input['name']! as String),
        );
      }
    }
    for (final MapEntry(:key, value: tool) in projectTools.entries) {
      if (!tool.appliesTo(engine.platform)) continue;
      if (readOnly && tool.mutates) continue;
      tools[key] = LoopTool(
        name: key,
        description: tool.description,
        schema: tool.inputSchema,
        mutates: tool.mutates,
        run: (input) async {
          Future<Object?> call() async => tool.execute(input, _ToolContext(this, allowObserve: !tool.mutates));
          if (!tool.mutates) return ToolOutput(_toolText(vault.redact(_stringify(await call()))));
          return perform(
            done: 'Ran $key.',
            attemptLabel: key,
            action: 'tool:$key',
            run: () async {
              final result = await call();
              lastToolResult = _toolText(vault.redact(_stringify(result)));
              return null;
            },
          ).then((out) => ToolOutput('Result: ${lastToolResult ?? ''}\n${out.text}', image: out.image));
        },
      );
    }
    return tools;
  }

  String? lastToolResult;

  static String _stringify(Object? value) => value == null
      ? 'done'
      : value is String
      ? value
      : jsonEncode(value, toEncodable: (v) => v.toString());

  static String _toolText(String text) => text.length > 16384 ? '${text.substring(0, 16384)}…[cut]' : text;

  // ----------------------------------------------------------------- loop

  /// Runs the model loop until `complete_step` is accepted.
  Future<LoopOutcome> runLoop({
    required LanguageModel model,
    required String system,
    required String opening,
    Pixels? openingPixels,
    required Map<String, LoopTool> tools,
    required Map<String, Map<String, Object?>> providerOptions,
  }) async {
    _Verdict? verdict;
    final transcript = StringBuffer();
    final verdictTool = LoopTool(
      name: 'complete_step',
      description:
          'Conclude the step with the final verdict. passed = the application behaved as required and you verified it. failed = the application did not behave as required. blocked = credentials, environment, or test setup prevented a product verdict; blocked requires errorCode.',
      schema: z.object({
        'status': z.enumOf(['passed', 'failed', 'blocked']),
        'summary': z
            .string()
            .min(1)
            .max(2000)
            .describe(
              'One to three sentences for the next step: what you did, what the screen shows now, and any value it will need. Under 400 characters.',
            ),
        'errorCode': z
            .enumOf(AgentErrorCode.modelCodes)
            .optional()
            .describe('Why the step failed or what blocked it. Only with status failed or blocked.'),
      }),
      run: (input) async {
        if (verdict != null) return const ToolOutput('The step already concluded.');
        final status = StepVerdictStatus.values.byName(input['status']! as String);
        final code = input['errorCode'] as String?;
        if (status == StepVerdictStatus.blocked && (code == null || !AgentErrorCode.blockable.contains(code))) {
          return ToolOutput(
            'Rejected: a blocked verdict requires errorCode naming what blocked you '
            '(one of ${AgentErrorCode.blockable.join(', ')}). If the application itself misbehaved, use status "failed" instead.',
          );
        }
        final ignored =
            status == StepVerdictStatus.passed ||
            (kind == StepKind.act && code == AgentErrorCode.assertionInconclusive);
        verdict = _Verdict(status, input['summary']! as String, ignored ? null : code);
        return const ToolOutput('Step concluded.');
      },
    );
    final all = {...tools, 'complete_step': verdictTool};
    final messages = <ModelMessage>[
      ModelMessage(MessageRole.user, [TextPart(opening), if (openingPixels != null) ImagePart(openingPixels.png)]),
    ];
    var failedStreak = 0;
    var lookStreak = 0;
    String? lastCall;
    var repeats = 0;
    var forceVerdict = false;
    while (true) {
      if (timedOut) {
        throw AgentError(
          AgentErrorCode.stepTimeout,
          'the step reached its deadline without a verdict',
          details: transcript.toString(),
        );
      }
      if (modelCalls >= maxModelCalls) {
        throw AgentError(
          AgentErrorCode.stepBudgetExhausted,
          'the step spent its $maxModelCalls model calls without a verdict',
          details: transcript.toString(),
        );
      }
      final windDown =
          forceVerdict ||
          modelCalls >= maxModelCalls - 1 ||
          (actions >= maxSteps && kind == StepKind.act) ||
          remaining < const Duration(seconds: 8);
      if (windDown && !forceVerdict) {
        _notice(
          messages,
          '[loop] The step budget is nearly spent ($modelCalls of $maxModelCalls model calls, $actions of $maxSteps actions). Call complete_step with your verdict now.',
        );
      }
      final response = await callModel(
        model,
        ModelRequest(
          system: system,
          messages: messages,
          tools: [for (final t in all.values) t.model],
          toolChoice: windDown ? ToolChoice.tool('complete_step') : ToolChoice.required,
          providerOptions: providerOptions,
        ),
      );
      if (response.text.isNotEmpty) transcript.writeln('assistant: ${_cut(vault.redact(response.text), 1000)}');
      if (response.toolCalls.isEmpty) {
        messages
          ..add(response.toMessage().text.isEmpty ? ModelMessage.assistant('(no reply)') : response.toMessage())
          ..add(ModelMessage.user(textReplyNotice));
        continue;
      }
      messages.add(response.toMessage());
      final results = <ToolResultPart>[];
      var turnFailed = false;
      var acted = false;
      for (final call in response.toolCalls) {
        final tool = all[call.name];
        final signature = '${call.name}${jsonEncode(call.input)}';
        repeats = signature == lastCall ? repeats + 1 : 0;
        lastCall = signature;
        ToolOutput output;
        if (tool == null) {
          output = ToolOutput('Unknown tool "${call.name}". Tools: ${all.keys.join(', ')}.');
        } else if (verdict != null) {
          output = const ToolOutput('The step already concluded; nothing after complete_step runs.');
        } else if (call.name == 'complete_step' &&
            call.input['status'] == 'passed' &&
            acted &&
            (turnFailed || _lastActionFailed)) {
          output = const ToolOutput(
            'Rejected: an action earlier in this turn failed, so its outcome is not verified. Read its result and act again, or conclude failed.',
          );
        } else {
          switch (tool.schema.strictKeys().validate(call.input)) {
            case SchemaFailure(:final issues):
              output = ToolOutput('Invalid input for ${call.name}: ${issues.join('; ')}');
              turnFailed = true;
            case SchemaSuccess(:final value):
              try {
                output = await tool.run(value);
              } on AgentError catch (error) {
                if (error.code == AgentErrorCode.stepTimeout || error.code == AgentErrorCode.cancelled) rethrow;
                output = ToolOutput('Error [${error.code}]: ${vault.redact(error.message)}');
                turnFailed = true;
              } on TestError catch (error) {
                output = ToolOutput('Error [${error.code}]: ${vault.redact(error.message)}');
                turnFailed = true;
              }
              if (tool.mutates) {
                acted = true;
                if (_lastActionFailed || output.text.startsWith('Error')) {
                  failedStreak += 1;
                  turnFailed = true;
                } else {
                  failedStreak = 0;
                }
              }
              lookStreak = tool.waiting ? lookStreak + 1 : 0;
          }
        }
        transcript.writeln(
          '${call.name}(${_cut(vault.redact(jsonEncode(call.input)), 400)}) → ${_cut(output.text.split('\n').first, 300)}',
        );
        results.add(
          ToolResultPart(
            id: call.id,
            name: call.name,
            text: output.text,
            image: output.image == null ? null : ImagePart(output.image!.png),
          ),
        );
      }
      messages.add(ModelMessage(MessageRole.tool, results));
      final concluded = verdict;
      if (concluded != null) {
        return LoopOutcome(
          status: concluded.status,
          summary: concluded.summary,
          errorCode: concluded.errorCode,
          transcript: transcript.toString(),
        );
      }
      if (failedStreak == 3) {
        _notice(messages, '[loop] Three actions in a row failed. Read the results, change approach, or conclude.');
      }
      if (failedStreak >= 5) {
        _notice(messages, '[loop] Five actions in a row failed. Conclude with complete_step now.');
        forceVerdict = true;
      }
      if (repeats == 2) {
        _notice(
          messages,
          '[loop] You sent the same call three times in a row. It will not change the outcome: try something else or conclude.',
        );
      }
      if (lookStreak == 12) _notice(messages, '[loop] Twelve looks in a row. Act or conclude.');
      if (lookStreak >= 20) forceVerdict = true;
    }
  }

  static void _notice(List<ModelMessage> messages, String text) {
    final last = messages.last;
    if (last.role == MessageRole.user) {
      messages[messages.length - 1] = ModelMessage(MessageRole.user, [...last.content, TextPart(text)]);
    } else {
      messages.add(ModelMessage.user(text));
    }
  }

  static String _cut(String text, int max) => text.length > max ? '${text.substring(0, max)}…' : text;

  /// One model call within the step's deadline, retried on a transient
  /// provider failure.
  Future<ModelResponse> callModel(LanguageModel model, ModelRequest request) async {
    for (var tryCount = 0; ; tryCount++) {
      final left = remaining;
      if (left == Duration.zero) throw AgentError(AgentErrorCode.stepTimeout, 'the step reached its deadline');
      modelCalls += 1;
      final watch = Stopwatch()..start();
      try {
        final response = await engine.runAsync(() => model.generate(request).timeout(left));
        usage = usage + response.usage;
        if (e2eDebug) {
          final what = response.toolCalls.isEmpty ? 'text' : response.toolCalls.map((c) => c.name).join(',');
          debugPrint(
            '[e2e]     model $model ${watch.elapsedMilliseconds}ms '
            'in=${response.usage.inputTokens} cached=${response.usage.cachedInputTokens} out=${response.usage.outputTokens} thinking=${response.usage.reasoningTokens} → $what',
          );
        }
        return response;
      } on TimeoutException {
        throw AgentError(AgentErrorCode.stepTimeout, 'the model did not answer before the step deadline');
      } on ModelException catch (error) {
        if (error.refused) throw AgentError(AgentErrorCode.modelRefused, error.message, cause: error);
        if (error.overflow) throw AgentError(AgentErrorCode.contextOverflow, error.message, cause: error);
        final transient = error.status == null || error.status == 429 || error.status! >= 500;
        // A rate limit or a provider hiccup is retried up to three times,
        // 2, 4, then 8 s later, while the step deadline allows.
        final backoff = Duration(seconds: 2 << tryCount);
        if (transient &&
            tryCount < 3 &&
            modelCalls < maxModelCalls &&
            remaining > backoff + const Duration(seconds: 3)) {
          if (e2eDebug) {
            debugPrint(
              '[e2e]     model $model failed (${error.status ?? 'network'}); retrying in ${backoff.inSeconds}s',
            );
          }
          await engine.runAsync(() => Future<void>.delayed(backoff));
          continue;
        }
        throw AgentError(
          error.status == 401 || error.status == 403
              ? AgentErrorCode.modelUnavailable
              : AgentErrorCode.modelProviderFailed,
          error.message,
          status: StepVerdictStatus.blocked,
          cause: error,
        );
      }
    }
  }
}

final class _ToolContext implements ToolContext {
  _ToolContext(this.step, {required this.allowObserve});
  final StepSession step;
  final bool allowObserve;

  @override
  String get platform => step.engine.platform;

  @override
  Future<Observation> observe({bool pixels = false}) {
    if (!allowObserve) {
      throw AgentError(AgentErrorCode.policyDenied, 'only read-only tools may request observations');
    }
    return step.engine.observe(pixels: pixels);
  }

  @override
  Future<String> tree() async => renderObservation(await observe(), step.vault).text;
}
