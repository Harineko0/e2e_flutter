/// Scrolling until a query has a visible match, and the poll cadence the
/// agent waits with.
library;

import 'dart:ui';

import '../engine/flutter_engine.dart';
import '../engine/node.dart';
import '../errors.dart';
import '../locator/query.dart';
import '../runner/attempt.dart';

/// The pauses between reads while a locator or matcher waits.
const pollIntervals = [
  Duration(milliseconds: 100),
  Duration(milliseconds: 250),
  Duration(milliseconds: 500),
  Duration(seconds: 1),
];

Duration pollDelay(int attempt, [List<Duration> intervals = pollIntervals]) =>
    intervals[attempt < intervals.length ? attempt : intervals.length - 1];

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
