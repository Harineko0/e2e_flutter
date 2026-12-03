/// The engine contract: a platform-neutral node tree the locators, the
/// agent, and the cache all read.
library;

import 'dart:typed_data';
import 'dart:ui';

/// The closed role vocabulary `getByRole` accepts. Every engine maps its
/// platform's element types onto these names.
const roles = <String>{
  'button', 'link', 'textbox', 'searchbox', 'combobox', 'listbox', 'option', 'checkbox', //
  'radio', 'radiogroup', 'switch', 'slider', 'spinbutton', 'progressbar', 'meter', 'image',
  'heading', 'tab', 'tablist', 'tabpanel', 'menu', 'menubar', 'menuitem', 'menuitemcheckbox',
  'menuitemradio', 'toolbar', 'tooltip', 'tree', 'treeitem', 'list', 'listitem', 'table', 'grid',
  'row', 'rowgroup', 'rowheader', 'cell', 'gridcell', 'columnheader', 'separator', 'group',
  'article', 'figure', 'form', 'status', 'alert', 'dialog', 'alertdialog', 'main', 'navigation',
  'banner', 'contentinfo', 'complementary', 'region',
};

/// Spellings `getByRole` accepts beside the vocabulary.
const roleAliases = <String, String>{'img': 'image'};

/// The vocabulary role behind a `getByRole` or `toHaveRole` argument.
String canonicalRole(String role) => roleAliases[role] ?? role;

/// What a field takes, deciding which secrets may fill it.
enum InputPurpose { username, password, oneTimeCode, genericSecret, none }

/// One node of an observed screen.
final class SemanticNode {
  SemanticNode({
    required this.id,
    this.role,
    this.name,
    this.text,
    this.value,
    this.selection,
    this.testId,
    this.inputPurpose = InputPurpose.none,
    this.states = const {},
    this.level,
    this.attributes = const {},
    this.rect,
    this.actions = const {},
    List<SemanticNode>? children,
  }) : children = children ?? [];

  /// Stable while the element exists: `n42`.
  final String id;
  final String? role;

  /// Accessible name.
  final String? name;

  /// Visible text.
  final String? text;

  /// Current input value; never set for a secure field.
  final String? value;
  final String? selection;

  /// Flutter `Semantics(identifier:)`, what `getByTestId` reads.
  final String? testId;
  final InputPurpose inputPurpose;

  /// `checked`, `disabled`, `selected`, `expanded`, `pressed`, `focused`,
  /// `hidden`, `secure`, `readonly`, `empty`; absent means not reported.
  final Map<String, bool> states;
  final int? level;

  /// Platform attributes, what `getAttribute` reads (`placeholder`, `hint`, `tooltip`).
  final Map<String, String> attributes;

  /// The node's box in logical pixels, screen space.
  final Rect? rect;

  /// Semantics actions the node takes: `tap`, `longPress`, `scrollUp`, …
  final Set<String> actions;
  final List<SemanticNode> children;

  bool get hidden => states['hidden'] == true;
  bool get visible => !hidden;
  bool get secure => states['secure'] == true;
  bool get disabled => states['disabled'] == true;
  bool get isTextField => role == 'textbox' || role == 'searchbox';

  /// The node and every descendant, depth first.
  Iterable<SemanticNode> get descendantsAndSelf sync* {
    yield this;
    for (final child in children) {
      yield* child.descendantsAndSelf;
    }
  }

  /// All text the subtree shows, whitespace collapsed: what `hasText` and
  /// `toHaveText` read.
  String get subtreeText {
    final parts = <String>[];
    for (final node in descendantsAndSelf) {
      final shown = node.text ?? node.name;
      if (shown != null && shown.isNotEmpty && !parts.contains(shown)) parts.add(shown);
      if (!node.secure && node.value != null && node.value!.isNotEmpty && node.isTextField) parts.add(node.value!);
    }
    return collapseText(parts.join(' '));
  }

  Offset? get center => rect?.center;

  @override
  String toString() => '#$id ${role ?? ''} ${name == null ? '' : '"$name"'}'.trim();
}

/// One capture of the screen.
final class Observation {
  Observation({
    required this.revision,
    required this.root,
    required this.viewport,
    this.location,
    this.keyboardVisible = false,
    this.pixels,
  });

  /// Changes whenever the tree text changes.
  final String revision;
  final SemanticNode root;
  final Size viewport;

  /// `<bundle id> / <screen title>`: what the replay cache anchors on.
  final String? location;
  final bool keyboardVisible;
  final Pixels? pixels;

  late final Map<String, SemanticNode> nodes = {for (final n in root.descendantsAndSelf) n.id: n};

  late final Map<String, SemanticNode> parents = () {
    final out = <String, SemanticNode>{};
    for (final node in root.descendantsAndSelf) {
      for (final child in node.children) {
        out[child.id] = node;
      }
    }
    return out;
  }();
}

/// A PNG screenshot.
final class Pixels {
  const Pixels({required this.png, required this.width, required this.height, this.scale = 1, this.maskedRegions = 0});
  final Uint8List png;
  final int width;
  final int height;

  /// Image pixels per logical pixel.
  final double scale;
  final int maskedRegions;
  String get mediaType => 'image/png';
}

final _whitespace = RegExp(r'\s+');

/// Text with runs of whitespace collapsed to one space, trimmed.
String collapseText(String text) => text.replaceAll(_whitespace, ' ').trim();
