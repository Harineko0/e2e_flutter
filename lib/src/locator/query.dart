/// Locator expressions and how they resolve against an observed tree.
library;

import '../engine/node.dart';
import '../errors.dart';

/// A text pattern: a string matched exactly (whitespace collapsed, case
/// sensitive), or case-insensitively as a substring with `exact: false`, or
/// a RegExp with its own flags.
final class TextPattern {
  TextPattern(Object match, {this.exact = true}) : match = _check(match);

  final Object match;
  final bool exact;

  static Object _check(Object match) {
    if (match is String || match is RegExp) return match;
    throw TestError(TestErrorCode.invalidArgument, 'a text match is a String or a RegExp, got ${match.runtimeType}');
  }

  bool matches(String? candidate) {
    if (candidate == null) return false;
    final text = collapseText(candidate);
    final m = match;
    if (m is RegExp) return m.hasMatch(text);
    final expected = collapseText(m as String);
    return exact ? text == expected : text.toLowerCase().contains(expected.toLowerCase());
  }

  @override
  String toString() {
    final m = match;
    if (m is RegExp) return '/${m.pattern}/${m.isCaseSensitive ? '' : 'i'}';
    return exact ? '"$m"' : '"$m", exact: false';
  }
}

/// The text matching helper for matchers: a list of patterns or one.
TextPattern textPattern(Object match, {bool exact = true, bool? ignoreCase}) {
  if (match is RegExp && ignoreCase != null) {
    return TextPattern(
      RegExp(
        match.pattern,
        caseSensitive: !ignoreCase,
        multiLine: match.isMultiLine,
        dotAll: match.isDotAll,
        unicode: match.isUnicode,
      ),
    );
  }
  if (match is String && ignoreCase == true) {
    return TextPattern(RegExp('^${RegExp.escape(collapseText(match))}\$', caseSensitive: false), exact: exact);
  }
  return TextPattern(match, exact: exact);
}

enum QueryKind { role, label, placeholder, text, displayValue, testId }

sealed class LocatorExpression {
  const LocatorExpression();

  /// The matches under [root], in traversal order. [scopeRoot] excludes the
  /// root itself (a scoped or relative query looks inside it).
  List<SemanticNode> resolve(SemanticNode root, {bool includeRoot = true});

  String describe();
}

final class QueryExpression extends LocatorExpression {
  const QueryExpression({
    required this.kind,
    required this.value,
    this.name,
    this.states = const {},
    this.level,
    this.visibleOnly = false,
    this.scope,
  });

  final QueryKind kind;
  final TextPattern value;
  final TextPattern? name;
  final Map<String, bool> states;
  final int? level;
  final bool visibleOnly;
  final LocatorExpression? scope;

  bool _matches(SemanticNode node) {
    if (visibleOnly && node.hidden) return false;
    switch (kind) {
      case QueryKind.role:
        if (node.hidden) return false;
        if (!value.matches(node.role)) return false;
        if (name != null && !name!.matches(node.name ?? node.text ?? '')) return false;
        for (final MapEntry(:key, :value) in states.entries) {
          if ((node.states[key] ?? false) != value) return false;
        }
        if (level != null && node.level != level) return false;
        return true;
      case QueryKind.label:
        if (node.role == 'text' || node.role == 'application') return false;
        return value.matches(node.name);
      case QueryKind.placeholder:
        return value.matches(node.attributes['placeholder']);
      case QueryKind.text:
        if (node.role == 'application') return false;
        return value.matches(node.text ?? (node.isTextField ? null : node.name));
      case QueryKind.displayValue:
        return !node.secure && value.matches(node.value);
      case QueryKind.testId:
        final id = node.testId;
        if (id == null) return false;
        if (value.matches(id)) return true;
        // An Android resource id `<package>:id/<id>` also answers to `<id>`.
        final slash = id.indexOf(':id/');
        return slash >= 0 && value.matches(id.substring(slash + 4));
    }
  }

  @override
  List<SemanticNode> resolve(SemanticNode root, {bool includeRoot = true}) {
    if (scope != null) {
      final out = <SemanticNode>[];
      for (final container in scope!.resolve(root, includeRoot: includeRoot)) {
        for (final match in _collect(container, includeRoot: false)) {
          if (!out.contains(match)) out.add(match);
        }
      }
      return out;
    }
    return _collect(root, includeRoot: includeRoot);
  }

  List<SemanticNode> _collect(SemanticNode root, {required bool includeRoot}) => [
    for (final node in root.descendantsAndSelf)
      if ((includeRoot || !identical(node, root)) && _matches(node)) node,
  ];

  @override
  String describe() {
    final prefix = scope == null ? '' : '${scope!.describe()} >> ';
    final kindName = kind.name[0].toUpperCase() + kind.name.substring(1);
    final extras = [
      if (name != null) 'name: $name',
      for (final MapEntry(:key, :value) in states.entries) '$key: $value',
      if (level != null) 'level: $level',
      if (visibleOnly) 'visible: true',
    ];
    final shown = kind == QueryKind.role ? '"${value.match}"' : value.toString();
    return '${prefix}getBy$kindName($shown${extras.isEmpty ? '' : ', ${extras.join(', ')}'})';
  }
}

final class FilterExpression extends LocatorExpression {
  FilterExpression(this.source, {this.hasText, this.hasNotText, this.has, this.hasNot}) {
    if (hasText == null && hasNotText == null && has == null && hasNot == null) {
      throw TestError(TestErrorCode.invalidArgument, 'filter() requires hasText, hasNotText, has, and/or hasNot');
    }
  }

  final LocatorExpression source;
  final TextPattern? hasText;
  final TextPattern? hasNotText;
  final LocatorExpression? has;
  final LocatorExpression? hasNot;

  @override
  List<SemanticNode> resolve(SemanticNode root, {bool includeRoot = true}) => [
    for (final node in source.resolve(root, includeRoot: includeRoot))
      if ((hasText == null || hasText!.matches(node.subtreeText)) &&
          (hasNotText == null || !hasNotText!.matches(node.subtreeText)) &&
          (has == null || has!.resolve(node, includeRoot: false).isNotEmpty) &&
          (hasNot == null || hasNot!.resolve(node, includeRoot: false).isEmpty))
        node,
  ];

  @override
  String describe() {
    final parts = [
      if (hasText != null) 'hasText: $hasText',
      if (hasNotText != null) 'hasNotText: $hasNotText',
      if (has != null) 'has: ${has!.describe()}',
      if (hasNot != null) 'hasNot: ${hasNot!.describe()}',
    ];
    return '${source.describe()}.filter({${parts.join(', ')}})';
  }
}

/// `first()`, `last()`, `nth(i)`.
final class IndexExpression extends LocatorExpression {
  IndexExpression(this.source, this.index) {
    if (index < -1) {
      throw TestError(TestErrorCode.invalidArgument, 'nth() index must be a nonnegative integer, got $index');
    }
  }

  final LocatorExpression source;

  /// -1 is last.
  final int index;

  @override
  List<SemanticNode> resolve(SemanticNode root, {bool includeRoot = true}) {
    final all = source.resolve(root, includeRoot: includeRoot);
    if (all.isEmpty) return const [];
    if (index == -1) return [all.last];
    return index < all.length ? [all[index]] : const [];
  }

  @override
  String describe() => switch (index) {
    -1 => '${source.describe()}.last()',
    0 => '${source.describe()}.first()',
    _ => '${source.describe()}.nth($index)',
  };
}

final class UnionExpression extends LocatorExpression {
  const UnionExpression(this.left, this.right);
  final LocatorExpression left;
  final LocatorExpression right;

  @override
  List<SemanticNode> resolve(SemanticNode root, {bool includeRoot = true}) {
    final both = {...left.resolve(root, includeRoot: includeRoot), ...right.resolve(root, includeRoot: includeRoot)};
    return [
      for (final node in root.descendantsAndSelf)
        if (both.contains(node)) node,
    ];
  }

  @override
  String describe() => '${left.describe()}.or(${right.describe()})';
}

/// A node by its id in the current tree: what the agent's actions and the
/// replay cache target.
final class NodeIdExpression extends LocatorExpression {
  const NodeIdExpression(this.id);
  final String id;

  @override
  List<SemanticNode> resolve(SemanticNode root, {bool includeRoot = true}) => [
    for (final node in root.descendantsAndSelf)
      if (node.id == id && (includeRoot || !identical(node, root))) node,
  ];

  @override
  String describe() => '#$id';
}
