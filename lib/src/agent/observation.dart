/// How a screen reaches a model: one redacted line per node, then only what
/// changed after each action.
library;

import 'dart:convert';
import 'dart:math' as math;

import '../engine/node.dart';
import '../secrets.dart';

const _maxIndent = 24;
const observedNameLimit = 200;
const observedTextLimit = 500;

/// One node as a line names it, without its id or indent: role, name, text,
/// the disambiguators, value, and the states that hold.
String describeNode(SemanticNode node, {SecretVault? vault, Set<String> ignoreStates = const {}}) {
  String clean(String value, int limit) {
    final redacted = vault == null ? value : vault.redact(value);
    final collapsed = collapseText(redacted);
    return collapsed.length > limit ? '${collapsed.substring(0, limit)}…' : collapsed;
  }

  final parts = <String>[];
  if (node.role != null && node.role!.isNotEmpty) parts.add(node.role!);
  final name = node.name == null ? '' : clean(node.name!, observedNameLimit);
  if (name.isNotEmpty) parts.add(jsonEncode(name));
  final text = node.text == null ? '' : clean(node.text!, observedTextLimit);
  if (text.isNotEmpty && text != name) parts.add('text=${jsonEncode(text)}');
  if (node.testId != null && node.testId!.isNotEmpty) parts.add('testid=${jsonEncode(clean(node.testId!, 200))}');
  final href = node.attributes['href'];
  if (href != null && href.isNotEmpty) parts.add('href=${jsonEncode(clean(href, 200))}');
  final placeholder = node.attributes['placeholder'];
  if (placeholder != null && placeholder.isNotEmpty && name.isEmpty) {
    parts.add('placeholder=${jsonEncode(clean(placeholder, observedNameLimit))}');
  }
  if (node.secure) {
    parts.add('value=<secure>');
  } else if (node.value != null && node.value!.isNotEmpty) {
    parts.add('value=${jsonEncode(clean(node.value!, observedTextLimit))}');
  }
  if (!node.secure && node.selection != null && node.selection!.isNotEmpty) {
    parts.add('selection=${jsonEncode(vault == null ? node.selection! : vault.redact(node.selection!))}');
  }
  if (node.isTextField && node.inputPurpose == InputPurpose.password) parts.add('purpose=password');
  final states = [
    for (final MapEntry(:key, :value) in node.states.entries)
      if (value && !ignoreStates.contains(key) && key != 'readonly') key,
    if (node.states['readonly'] == true && !ignoreStates.contains('readonly')) 'readonly',
  ];
  if (node.level != null && node.role == 'heading') parts.add('level=${node.level}');
  if (states.isNotEmpty) parts.add('[${states.join(' ')}]');
  return parts.join(' ');
}

String formatNode(SemanticNode node, int depth, {SecretVault? vault}) {
  final description = describeNode(node, vault: vault);
  return '${' ' * math.min(depth, _maxIndent)}#${node.id}${description.isEmpty ? '' : ' $description'}';
}

/// A rendered screen: its text and whether the byte budget cut it.
final class RenderedObservation {
  const RenderedObservation(this.text, {required this.truncated, required this.lines});
  final String text;
  final bool truncated;

  /// Node id to its line (without indent), for change tracking.
  final Map<String, String> lines;
}

const _truncationMarker = '[observation truncated at the resolved observation byte limit]';

/// The tree as the model reads it, at most [maxBytes]. Hidden nodes are
/// listed and marked `[hidden]`, as the npm package lists them, unless
/// [includeHidden] is false.
RenderedObservation renderObservation(
  Observation observation,
  SecretVault vault, {
  int maxBytes = 262144,
  bool includeHidden = true,
}) {
  final out = <String>[];
  final lines = <String, String>{};
  var bytes = 0;
  var cut = false;
  final budget = math.max(0, maxBytes - utf8.encode('$_truncationMarker\n').length);
  void emit(SemanticNode node, int depth) {
    if (cut) return;
    final skip = node.hidden && !includeHidden && node.id != observation.root.id;
    if (!skip) {
      final line = formatNode(node, depth, vault: vault);
      final size = utf8.encode('$line\n').length;
      if (out.isNotEmpty && bytes + size > budget) {
        cut = true;
        return;
      }
      bytes += size;
      out.add(line);
      lines[node.id] = line.trimLeft();
    }
    for (final child in node.children) {
      emit(child, skip ? depth : depth + 1);
    }
  }

  emit(observation.root, 0);
  if (cut) out.add(_truncationMarker);
  return RenderedObservation(out.join('\n'), truncated: cut, lines: lines);
}

/// The number of listed controls the agent can act on.
int interactiveNodeCount(Observation observation) => observation.root.descendantsAndSelf
    .where(
      (n) => n.visible && (n.actions.contains('tap') || n.isTextField || n.actions.any((a) => a.startsWith('scroll'))),
    )
    .length;

/// One step's view of the screen: the first screen whole, then changes.
final class ScreenPresenter {
  ScreenPresenter(this.vault, {this.maxBytes = 262144});

  final SecretVault vault;
  final int maxBytes;
  Map<String, String>? _last;

  String _header(Observation observation, String lead) {
    final location = observation.location == null ? '' : ' location=${jsonEncode(observation.location)}';
    final keyboard = observation.keyboardVisible ? ' keyboard="shown"' : '';
    return '$lead (revision="${observation.revision}"$location viewport="${observation.viewport.width.round()}x${observation.viewport.height.round()}"$keyboard):';
  }

  /// The whole screen, which replaces what the model had.
  String open(Observation observation) {
    final rendered = renderObservation(observation, vault, maxBytes: maxBytes);
    _last = rendered.lines;
    return '${_header(observation, 'Current screen')}\n${rendered.text}'
        '${rendered.truncated ? '\nThe observation above is incomplete: nodes past its cut are on screen but not listed.' : ''}';
  }

  /// What changed since the screen last presented: one line per node, or the
  /// whole screen when most of it changed.
  String update(
    Observation observation, {
    required String lead,
    bool expectChange = true,
    bool keyboardWasVisible = false,
  }) {
    final previous = _last;
    if (previous == null) return '$lead\n${open(observation)}';
    final rendered = renderObservation(observation, vault, maxBytes: maxBytes);
    final current = rendered.lines;
    final added = <String>[];
    final changed = <String>[];
    final removed = <String>[];
    for (final MapEntry(:key, :value) in current.entries) {
      final before = previous[key];
      if (before == null) {
        added.add('added $value');
      } else if (before != value) {
        changed.add('changed $value (was: ${before.replaceFirst('#$key', '').trim()})');
      }
    }
    for (final key in previous.keys) {
      if (!current.containsKey(key)) removed.add('removed #$key');
    }
    final total = math.max(1, math.max(previous.length, current.length));
    final churn = added.length + removed.length + changed.length;
    final keyboardNote = keyboardWasVisible && !observation.keyboardVisible
        ? '\nThe on-screen keyboard closed: this action may only have dismissed it.'
        : '';
    if (churn > 0 && (churn / total > 0.5 || added.length + removed.length > 60)) {
      _last = current;
      return '$lead$keyboardNote\n${_header(observation, 'Current screen')}\n${rendered.text}';
    }
    _last = current;
    if (churn == 0) {
      final note = expectChange ? ' No listed node changed; a drawn change is still possible.' : '';
      return '$lead$keyboardNote$note\n${_header(observation, 'Screen unchanged')}';
    }
    return ['$lead$keyboardNote', _header(observation, 'Changes'), ...removed, ...changed, ...added].join('\n');
  }
}
