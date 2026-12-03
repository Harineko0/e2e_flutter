/// `screen` and its locators: semantic queries and the actions on their
/// matches, with no model call.
library;

import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../agent/observation.dart';
import '../engine/flutter_engine.dart';
import '../engine/node.dart';
import '../errors.dart';
import '../runner/attempt.dart';
import '../secrets.dart';
import 'query.dart';

export '../engine/flutter_engine.dart' show Momentum, ScrollDirection;

/// The pauses between reads while a locator or matcher waits.
const pollIntervals = [
  Duration(milliseconds: 100),
  Duration(milliseconds: 250),
  Duration(milliseconds: 500),
  Duration(seconds: 1),
];

Duration pollDelay(int attempt, [List<Duration> intervals = pollIntervals]) =>
    intervals[attempt < intervals.length ? attempt : intervals.length - 1];

/// A viewport point: logical pixels, or a percentage string (`'50%'`).
final class ScreenPoint {
  const ScreenPoint(this.x, this.y);
  final Object x;
  final Object y;

  Offset resolve(Size viewport) => Offset(_coordinate(x, viewport.width, 'x'), _coordinate(y, viewport.height, 'y'));

  static double _coordinate(Object value, double extent, String axis) {
    if (value is num) return value.toDouble();
    if (value is String && value.endsWith('%')) {
      final percent = double.tryParse(value.substring(0, value.length - 1));
      if (percent != null && percent >= 0 && percent <= 100) return extent * percent / 100;
    }
    throw TestError(
      TestErrorCode.invalidArgument,
      '$axis must be a number or a percentage "0%" through "100%", got $value',
    );
  }

  @override
  String toString() => '{x: $x, y: $y}';
}

/// The host a screen acts through: the running attempt.
Attempt _attempt(String api) => Attempt.require(api);

abstract class _Queries {
  LocatorExpression? get _scope;

  Locator _locator(LocatorExpression expression);

  /// A lazy role query: `getByRole('button', name: 'Sign in')`. A role query
  /// never matches a node hidden from the accessibility tree.
  Locator getByRole(
    String role, {
    Object? name,
    bool exact = true,
    bool visible = false,
    bool? checked,
    bool? disabled,
    bool? selected,
    bool? expanded,
    bool? pressed,
    int? level,
  }) {
    final canonical = canonicalRole(role);
    if (!roles.contains(canonical)) {
      throw TestError(TestErrorCode.invalidArgument, 'unknown role "$role"; roles are ${roles.join(', ')}');
    }
    if (level != null && (level < 1 || level > 6))
      throw TestError(TestErrorCode.invalidArgument, 'level is 1 through 6');
    return _locator(
      QueryExpression(
        kind: QueryKind.role,
        value: TextPattern(canonical),
        name: name == null ? null : TextPattern(name, exact: exact),
        states: {
          'checked': ?checked,
          'disabled': ?disabled,
          'selected': ?selected,
          'expanded': ?expanded,
          'pressed': ?pressed,
        },
        level: level,
        visibleOnly: visible,
        scope: _scope,
      ),
    );
  }

  /// A lazy accessible-label query.
  Locator getByLabel(Object text, {bool exact = true, bool visible = false}) =>
      _text(QueryKind.label, text, exact, visible);

  /// A lazy placeholder (hint text) query.
  Locator getByPlaceholder(Object text, {bool exact = true, bool visible = false}) =>
      _text(QueryKind.placeholder, text, exact, visible);

  /// A lazy visible-text query.
  Locator getByText(Object text, {bool exact = true, bool visible = false}) =>
      _text(QueryKind.text, text, exact, visible);

  /// A lazy displayed-value query.
  Locator getByDisplayValue(Object value, {bool exact = true, bool visible = false}) =>
      _text(QueryKind.displayValue, value, exact, visible);

  /// A lazy test-id query on `Semantics(identifier:)`.
  Locator getByTestId(Object id, {bool visible = false}) => _text(QueryKind.testId, id, true, visible);

  Locator _text(QueryKind kind, Object text, bool exact, bool visible) => _locator(
    QueryExpression(
      kind: kind,
      value: TextPattern(text, exact: exact),
      visibleOnly: visible,
      scope: _scope,
    ),
  );

  /// Taps a viewport point, in pixels or percentages, with no node behind it.
  Future<void> tapAt(ScreenPoint point, {Duration? timeout}) {
    final attempt = _attempt('screen.tapAt');
    return attempt.step('screen.tapAt', '$point', (_) async {
      final offset = point.resolve(attempt.engine.viewport);
      await attempt.engine.tapAt(offset);
      attempt.cache.recordManual();
    });
  }

  /// Double-taps a viewport point.
  Future<void> doubleTapAt(ScreenPoint point, {Duration? timeout}) {
    final attempt = _attempt('screen.doubleTapAt');
    return attempt.step('screen.doubleTapAt', '$point', (_) async {
      await attempt.engine.doubleTapAt(point.resolve(attempt.engine.viewport));
      attempt.cache.recordManual();
    });
  }

  /// A viewport-level swipe: in a [direction], or along a path [from] → [to].
  Future<void> swipe({
    ScrollDirection? direction,
    Momentum momentum = Momentum.none,
    ScreenPoint? from,
    ScreenPoint? to,
    Duration? duration,
  }) {
    final attempt = _attempt('screen.swipe');
    if ((direction == null) == (from == null || to == null)) {
      throw TestError(TestErrorCode.invalidArgument, 'swipe takes a direction, or from and to');
    }
    return attempt.step('screen.swipe', direction?.name ?? '$from → $to', (_) async {
      final engine = attempt.engine;
      if (direction != null) {
        await engine.swipe(direction, momentum: momentum);
      } else {
        await engine.dragFrom(
          from!.resolve(engine.viewport),
          to!.resolve(engine.viewport),
          duration: duration ?? const Duration(milliseconds: 300),
        );
      }
      attempt.cache.recordManual();
    });
  }

  /// Scrolls until [target] resolves visibly or [timeout] passes.
  Future<void> scrollUntilVisible(
    Locator target, {
    ScrollDirection direction = ScrollDirection.down,
    Momentum momentum = Momentum.slow,
    Duration? timeout,
  }) {
    final attempt = _attempt('screen.scrollUntilVisible');
    return attempt.step('screen.scrollUntilVisible', target.toString(), (_) async {
      await scrollUntil(attempt, target._expression, direction, timeout ?? attempt.config.actionTimeout);
    });
  }
}

/// Pages [direction] until [expression] has a visible match.
Future<void> scrollUntil(
  Attempt attempt,
  LocatorExpression expression,
  ScrollDirection direction,
  Duration timeout, {
  SemanticNode? within,
}) async {
  final engine = attempt.engine;
  final deadline = engine.now().add(attempt.bounded(timeout));
  String? lastRevision;
  var unchanged = 0;
  while (true) {
    final observation = await engine.observe();
    final matches = expression.resolve(observation.root);
    if (matches.any((n) => n.visible)) return;
    final hidden = matches.where((n) => n.hidden).toList();
    if (hidden.length == 1 && hidden.single.actions.contains('showOnScreen')) {
      await engine.performAction(hidden.single, SemanticsAction.showOnScreen);
      continue;
    }
    if (engine.now().isAfter(deadline)) {
      throw AgentError(
        AgentErrorCode.locatorNotFound,
        '${expression.describe()} did not come into view within ${timeout.inMilliseconds}ms',
      );
    }
    if (observation.revision == lastRevision) {
      unchanged += 1;
      if (unchanged >= 3) {
        throw AgentError(
          AgentErrorCode.locatorNotFound,
          '${expression.describe()} is not in the list: scrolling ${direction.name} reached the end',
        );
      }
    } else {
      unchanged = 0;
    }
    lastRevision = observation.revision;
    final area = within?.rect ?? _scrollArea(observation)?.rect;
    await engine.swipe(direction, within: area?.deflate(8), fraction: 0.5);
  }
}

SemanticNode? _scrollArea(Observation observation) {
  SemanticNode? best;
  for (final node in observation.root.descendantsAndSelf) {
    if (node.visible && node.actions.any((a) => a.startsWith('scroll')) && node.rect != null) {
      if (best == null || node.rect!.width * node.rect!.height > best.rect!.width * best.rect!.height) best = node;
    }
  }
  return best;
}

/// The whole screen: queries, viewport gestures, and the tree.
final class Screen extends _Queries {
  Screen();

  @override
  LocatorExpression? get _scope => null;

  @override
  Locator _locator(LocatorExpression expression) => Locator._(expression);

  /// The screen once, as the agent reads it: one node per line, secrets redacted.
  Future<String> tree() async {
    final attempt = _attempt('screen.tree');
    final observation = await attempt.engine.observe();
    return renderObservation(observation, attempt.vault, maxBytes: 1 << 20).text;
  }

  /// Prints [tree] to the test output.
  Future<void> debug() async => debugPrint(await tree());

  /// Pausing for a terminal is not available inside a device test.
  Future<void> pause() async => throw TestError(
    TestErrorCode.unsupportedCapability,
    'screen.pause() needs a terminal; use screen.debug() on a device',
  );
}

/// A lazy query and the actions on its one match.
final class Locator extends _Queries {
  Locator._(this._expression);

  final LocatorExpression _expression;

  LocatorExpression get expression => _expression;

  @override
  LocatorExpression? get _scope => _expression;

  @override
  Locator _locator(LocatorExpression expression) => Locator._(expression);

  @override
  String toString() => _expression.describe();

  // --------------------------------------------------------------- chaining

  Locator filter({Object? hasText, Object? hasNotText, Locator? has, Locator? hasNot}) => Locator._(
    FilterExpression(
      _expression,
      hasText: hasText == null ? null : TextPattern(hasText, exact: false),
      hasNotText: hasNotText == null ? null : TextPattern(hasNotText, exact: false),
      has: has?._expression,
      hasNot: hasNot?._expression,
    ),
  );

  Locator or(Locator other) => Locator._(UnionExpression(_expression, other._expression));
  Locator first() => Locator._(IndexExpression(_expression, 0));
  Locator last() => Locator._(IndexExpression(_expression, -1));
  Locator nth(int index) {
    if (index < 0)
      throw TestError(TestErrorCode.invalidArgument, 'nth() index must be a nonnegative integer, got $index');
    return Locator._(IndexExpression(_expression, index));
  }

  // --------------------------------------------------------------- resolving

  /// The current matches, without waiting.
  Future<List<SemanticNode>> resolveNow() async {
    final attempt = _attempt('locator');
    final observation = await attempt.engine.observe();
    return _expression.resolve(observation.root);
  }

  /// Waits for exactly one match that satisfies [ready]; fails fast on two.
  Future<SemanticNode> _one(
    Attempt attempt, {
    Duration? timeout,
    bool visible = true,
    bool enabled = false,
    String action = 'act on',
  }) async {
    final engine = attempt.engine;
    engine.requireOpen();
    final budget = attempt.bounded(timeout ?? attempt.config.actionTimeout);
    final deadline = engine.now().add(budget);
    var tries = 0;
    var scrolled = false;
    String? lastProblem;
    while (true) {
      final observation = await engine.observe();
      final matches = _expression.resolve(observation.root);
      if (matches.length > 1) {
        throw AgentError(
          AgentErrorCode.locatorAmbiguous,
          '$this matched ${matches.length} nodes; use filter(), first(), or nth() to find one',
          details: matches.take(5).map((n) => '  ${describeNode(n)}').join('\n'),
        );
      }
      if (matches.length == 1) {
        final node = matches.single;
        if (visible && node.hidden) {
          if (!scrolled && node.actions.contains('showOnScreen')) {
            scrolled = true;
            await engine.performAction(node, SemanticsAction.showOnScreen);
            continue;
          }
          lastProblem = 'is not visible';
        } else if (enabled && node.disabled) {
          lastProblem = 'is disabled';
        } else {
          return node;
        }
      } else {
        lastProblem = null;
      }
      if (!engine.now().isBefore(deadline)) {
        if (lastProblem != null) {
          throw AgentError(
            AgentErrorCode.actionFailed,
            'cannot $action $this: the match $lastProblem after ${budget.inMilliseconds}ms',
          );
        }
        throw AgentError(AgentErrorCode.locatorNotFound, '$this matched nothing within ${budget.inMilliseconds}ms');
      }
      await engine.wait(pollDelay(tries++));
    }
  }

  Offset _point(Attempt attempt, SemanticNode node, [Offset? position]) {
    final rect = node.rect;
    if (rect == null) throw AgentError(AgentErrorCode.actionFailed, '$this has no box to act on');
    if (position != null) return rect.topLeft + position;
    final engine = attempt.engine;
    final screen = Offset.zero & engine.viewport;
    final clipped = rect.intersect(screen);
    return clipped.isEmpty ? rect.center : clipped.center;
  }

  Future<T> _act<T>(String api, String detail, Future<T> Function(Attempt attempt) body) {
    final attempt = _attempt('locator.$api');
    return attempt.step('locator.$api', detail.isEmpty ? '$this' : '$this $detail', (_) => body(attempt));
  }

  // ----------------------------------------------------------------- actions

  /// Taps the one match, [count] times in a row; with [position], that point of its box.
  Future<void> tap({Offset? position, int count = 1, Duration? timeout}) {
    if (count < 1 || count > 200) throw TestError(TestErrorCode.invalidArgument, 'count is 1 through 200');
    if (count > 1 && position != null) {
      throw TestError(TestErrorCode.invalidArgument, 'a tap count above 1 is not combined with position');
    }
    return _act('tap', '', (attempt) async {
      final node = await _one(attempt, timeout: timeout, enabled: true, action: 'tap');
      final point = _point(attempt, node, position);
      if (count == 1) {
        await attempt.engine.tapAt(point);
      } else if (count == 2) {
        await attempt.engine.doubleTapAt(point);
      } else {
        await attempt.engine.multiTapAt(point, count);
      }
      attempt.cache.recordManual();
    });
  }

  Future<void> click({Offset? position, int count = 1, Duration? timeout}) =>
      tap(position: position, count: count, timeout: timeout);

  Future<void> doubleTap({Duration? timeout}) => _act('doubleTap', '', (attempt) async {
    final node = await _one(attempt, timeout: timeout, enabled: true, action: 'double-tap');
    await attempt.engine.doubleTapAt(_point(attempt, node));
    attempt.cache.recordManual();
  });

  Future<void> dblclick({Duration? timeout}) => doubleTap(timeout: timeout);

  /// Long-presses the one match; [duration] 100 ms through 10 s.
  Future<void> longPress({Duration? duration, Duration? timeout}) {
    if (duration != null && (duration.inMilliseconds < 100 || duration.inMilliseconds > 10000)) {
      throw TestError(TestErrorCode.invalidArgument, 'longPress duration is 100 through 10000 ms');
    }
    return _act('longPress', '', (attempt) async {
      final node = await _one(attempt, timeout: timeout, enabled: true, action: 'long-press');
      await attempt.engine.longPressAt(_point(attempt, node), duration: duration);
      attempt.cache.recordManual();
    });
  }

  /// Fills the one input with [value], a `String` or a [Secret]. A secret's
  /// value is never logged.
  Future<void> fill(Object value, {Duration? timeout}) {
    if (value is! String && value is! Secret) {
      throw TestError(TestErrorCode.invalidArgument, 'fill takes a String or a Secret');
    }
    return _act('fill', value is Secret ? '<secret:${value.name}>' : jsonQuote(value as String), (attempt) async {
      final node = await _one(attempt, timeout: timeout, enabled: true, action: 'fill');
      if (!node.isTextField)
        throw AgentError(AgentErrorCode.actionFailed, 'cannot fill $this: it is a ${node.role}, not a text field');
      final text = switch (value) {
        Secret() => await _revealFor(attempt, value, node),
        _ => value as String,
      };
      await attempt.engine.fill(_point(attempt, node), text);
      attempt.cache.recordManual();
    });
  }

  static Future<String> _revealFor(Attempt attempt, Secret secret, SemanticNode node) async {
    if (secret.purpose == SecretPurpose.password && !node.secure) {
      throw AgentError(AgentErrorCode.policyDenied, 'the password ${secret.name} fills only a secure (obscured) field');
    }
    return attempt.vault.reveal(secret);
  }

  /// Focuses the one input and types [text] one character at a time.
  Future<void> pressSequentially(String text, {Duration? delay, Duration? timeout}) =>
      _act('pressSequentially', jsonQuote(text), (attempt) async {
        final node = await _one(attempt, timeout: timeout, enabled: true, action: 'type into');
        await attempt.engine.tapAt(_point(attempt, node));
        await attempt.engine.typeText(text, delay: delay ?? const Duration(milliseconds: 16));
        attempt.cache.recordManual();
      });

  Future<void> clear({Duration? timeout}) => _act('clear', '', (attempt) async {
    final node = await _one(attempt, timeout: timeout, enabled: true, action: 'clear');
    await attempt.engine.fill(_point(attempt, node), '');
    attempt.cache.recordManual();
  });

  /// Sends one key to the one match: it is focused first.
  Future<void> press(String key, {Duration? timeout}) => _act('press', key, (attempt) async {
    final node = await _one(attempt, timeout: timeout, action: 'press a key on');
    if (node.states['focused'] != true) await attempt.engine.tapAt(_point(attempt, node));
    await attempt.engine.pressKey(key);
    attempt.cache.recordManual();
  });

  Future<void> check({Duration? timeout}) => _setChecked(true, timeout);
  Future<void> uncheck({Duration? timeout}) => _setChecked(false, timeout);

  Future<void> _setChecked(bool checked, Duration? timeout) => _act(checked ? 'check' : 'uncheck', '', (attempt) async {
    final node = await _one(attempt, timeout: timeout, enabled: true, action: checked ? 'check' : 'uncheck');
    final current = node.states['checked'];
    if (current == null) throw AgentError(AgentErrorCode.actionFailed, '$this has no checked state');
    if (current == checked) return;
    await attempt.engine.tapAt(_point(attempt, node));
    final after = _expression.resolve((await attempt.engine.observe()).root);
    if (after.length == 1 && after.single.states['checked'] != checked) {
      throw AgentError(AgentErrorCode.actionFailed, '$this did not become ${checked ? 'checked' : 'unchecked'}');
    }
    attempt.cache.recordManual();
  });

  Future<void> focus({Duration? timeout}) => _act('focus', '', (attempt) async {
    final node = await _one(attempt, timeout: timeout, action: 'focus');
    if (node.actions.contains('focus')) {
      await attempt.engine.performAction(node, SemanticsAction.focus);
    } else {
      await attempt.engine.tapAt(_point(attempt, node));
    }
  });

  Future<void> blur({Duration? timeout}) => _act('blur', '', (attempt) async {
    final node = await _one(attempt, timeout: timeout, visible: false, action: 'blur');
    if (node.states['focused'] == true) await attempt.engine.unfocus();
  });

  /// Drags the one match onto [target].
  Future<void> dragTo(Locator target, {Duration? timeout}) => _act('dragTo', '→ $target', (attempt) async {
    final from = await _one(attempt, timeout: timeout, action: 'drag');
    final to = await target._one(attempt, timeout: timeout, action: 'drop on');
    await attempt.engine.dragFrom(
      _point(attempt, from),
      target._point(attempt, to),
      duration: const Duration(milliseconds: 600),
    );
    attempt.cache.recordManual();
  });

  Future<void> scrollIntoView({Duration? timeout}) => _act('scrollIntoView', '', (attempt) async {
    final matches = _expression.resolve((await attempt.engine.observe()).root);
    if (matches.length > 1) {
      throw AgentError(AgentErrorCode.locatorAmbiguous, '$this matched ${matches.length} nodes');
    }
    await scrollUntil(attempt, _expression, ScrollDirection.down, timeout ?? attempt.config.actionTimeout);
  });

  /// A swipe inside the one match: a carousel, a list row's actions.
  @override
  Future<void> swipe({
    ScrollDirection? direction,
    Momentum momentum = Momentum.none,
    ScreenPoint? from,
    ScreenPoint? to,
    Duration? duration,
    Duration? timeout,
  }) {
    if (direction == null) throw TestError(TestErrorCode.invalidArgument, 'locator.swipe takes a direction');
    return _act('swipe', direction.name, (attempt) async {
      final node = await _one(attempt, timeout: timeout, action: 'swipe');
      await attempt.engine.swipe(direction, within: node.rect, momentum: momentum, fraction: 0.7);
      attempt.cache.recordManual();
    });
  }

  Future<void> selectOption(Object value, {Duration? timeout}) async => _unsupported('selectOption');
  Future<void> setInputFiles(Object files, {Duration? timeout}) async => _unsupported('setInputFiles');
  Future<void> secondaryTap({Duration? timeout}) async => _unsupported('secondaryTap');
  Future<void> hover({Duration? timeout}) async => _unsupported('hover');

  Never _unsupported(String api) => throw TestError(
    TestErrorCode.unsupportedCapability,
    'locator.$api is not supported on a device; use taps and swipes on native controls',
  );

  // ------------------------------------------------------------------- reads

  /// The one match's normalized text, once a match exists.
  Future<String?> textContent({Duration? timeout}) => _read('textContent', timeout, (node) {
    if (node.secure) throw AgentError(AgentErrorCode.policyDenied, 'reading a secure field is denied: $this');
    final text = node.subtreeText;
    return text.isEmpty ? null : text;
  });

  /// The one input's current value.
  Future<String> inputValue({Duration? timeout}) => _read('inputValue', timeout, (node) {
    if (node.secure) throw AgentError(AgentErrorCode.policyDenied, 'reading a secure field is denied: $this');
    if (!node.isTextField && node.role != 'slider' && node.value == null) {
      throw AgentError(AgentErrorCode.actionFailed, '$this has no value: it is a ${node.role}');
    }
    return node.value ?? '';
  });

  Future<String?> getAttribute(String name, {Duration? timeout}) =>
      _read('getAttribute', timeout, (node) => node.attributes[name]);

  Future<T> _read<T>(String api, Duration? timeout, T Function(SemanticNode node) read) {
    final attempt = _attempt('locator.$api');
    return attempt.step(
      'locator.$api',
      '$this',
      (_) async => read(await _one(attempt, timeout: timeout, visible: false, action: 'read')),
    );
  }

  Future<SemanticNode?> _peek() async {
    final matches = await resolveNow();
    if (matches.length > 1) {
      throw AgentError(AgentErrorCode.locatorAmbiguous, '$this matched ${matches.length} nodes');
    }
    return matches.firstOrNull;
  }

  Future<bool> isVisible() async => (await _peek())?.visible ?? false;
  Future<bool> isHidden() async => !(await isVisible());
  Future<bool> isEnabled() async {
    final node = await _peek();
    if (node == null) throw AgentError(AgentErrorCode.locatorNotFound, '$this matched nothing');
    return !node.disabled;
  }

  Future<bool> isDisabled() async => !(await isEnabled());

  Future<bool> isChecked() async {
    final node = await _peek();
    if (node == null) throw AgentError(AgentErrorCode.locatorNotFound, '$this matched nothing');
    final checked = node.states['checked'];
    if (checked == null) throw AgentError(AgentErrorCode.actionFailed, '$this has no checked state');
    return checked;
  }

  /// The match's box in logical pixels, null without a match.
  Future<Rect?> boundingBox() async => (await _peek())?.rect;

  /// Saves a screenshot of the match's region and returns its path.
  Future<String> screenshot([String? label]) async {
    final attempt = _attempt('locator.screenshot');
    final node = await _one(attempt, action: 'screenshot');
    return saveScreenshot(attempt, label ?? 'element', crop: node.rect);
  }

  Future<int> count() async => (await resolveNow()).length;

  Future<List<Locator>> all() async {
    final n = await count();
    return [for (var i = 0; i < n; i++) nth(i)];
  }

  Future<List<String>> allTextContents() async => [for (final node in await resolveNow()) node.subtreeText];

  /// Waits for `attached`, `detached`, `visible` (default), or `hidden`.
  Future<void> waitFor({String state = 'visible', Duration? timeout}) {
    const states = {'attached', 'detached', 'visible', 'hidden'};
    if (!states.contains(state)) throw TestError(TestErrorCode.invalidArgument, 'state is one of ${states.join(', ')}');
    final attempt = _attempt('locator.waitFor');
    return attempt.step('locator.waitFor', '$this $state', (_) async {
      final engine = attempt.engine;
      final budget = attempt.bounded(timeout ?? attempt.config.actionTimeout);
      final deadline = engine.now().add(budget);
      var tries = 0;
      while (true) {
        final matches = _expression.resolve((await engine.observe()).root);
        if (matches.length > 1 && (state == 'attached' || state == 'visible')) {
          throw AgentError(AgentErrorCode.locatorAmbiguous, '$this matched ${matches.length} nodes');
        }
        final done = switch (state) {
          'attached' => matches.length == 1,
          'detached' => matches.isEmpty,
          'visible' => matches.length == 1 && matches.single.visible,
          _ => matches.isEmpty || matches.every((n) => n.hidden),
        };
        if (done) return;
        if (!engine.now().isBefore(deadline)) {
          throw AgentError(
            AgentErrorCode.locatorNotFound,
            '$this did not become $state within ${budget.inMilliseconds}ms',
          );
        }
        await engine.wait(pollDelay(tries++));
      }
    });
  }
}

/// Writes a screenshot of the screen (or [crop] of it) under the results
/// directory and returns its path; on a device it is also kept in the report.
Future<String> saveScreenshot(Attempt attempt, String label, {Rect? crop}) async {
  final pixels = await attempt.engine.screenshot();
  if (pixels == null) throw AgentError(AgentErrorCode.actionFailed, 'the screen could not be captured');
  return attempt.artifacts.saveScreenshot(label, pixels, crop: crop);
}

String jsonQuote(String text) => '"${text.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
