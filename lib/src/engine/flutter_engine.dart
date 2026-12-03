/// The Flutter engine: reads the app's semantics tree as the screen and
/// drives the app through [WidgetTester], in the app's own process. It is
/// the port of `@e2e-dev/mobile` for Flutter apps on Android and iOS.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show CheckedState, SemanticsInputType, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../errors.dart';
import 'node.dart';

/// A direction for scrolls and swipes: the way the content moves into view.
enum ScrollDirection { up, down, left, right }

/// Fling strength of a swipe.
enum Momentum { none, slow, fast }

/// How the app under test is started inside the test process.
final class AppLauncher {
  const AppLauncher({this.builder, this.main, this.clearState});

  /// Builds the app's root widget: `() => const MyApp()`.
  final Widget Function()? builder;

  /// Or the app's `main`, which calls `runApp` itself.
  final FutureOr<void> Function()? main;

  /// Clears persisted state (preferences, databases, keychain) before a fresh launch.
  final FutureOr<void> Function()? clearState;
}

class FlutterEngine {
  FlutterEngine(this.tester, {required this.launcher, this.bundleId, this.settleTimeout = const Duration(seconds: 3)});

  final WidgetTester tester;
  final AppLauncher launcher;
  final String? bundleId;

  /// The longest an action waits for the screen to stop changing.
  final Duration settleTimeout;

  bool _open = false;
  int _launches = 0;

  bool get isOpen => _open;

  TestWidgetsFlutterBinding get binding => tester.binding;

  String get platform => switch (defaultTargetPlatform) {
    TargetPlatform.iOS => 'ios',
    TargetPlatform.android => 'android',
    TargetPlatform.macOS => 'macos',
    TargetPlatform.windows => 'windows',
    TargetPlatform.linux => 'linux',
    TargetPlatform.fuchsia => 'fuchsia',
  };

  // ---------------------------------------------------------------- time

  DateTime now() => binding.clock.now();

  /// Waits [duration], rendering frames meanwhile.
  Future<void> wait(Duration duration) => tester.pump(duration);

  /// Runs real asynchronous work (network, files) from inside the test, in
  /// both the live device binding and the fake-async host binding. Errors
  /// propagate.
  Future<T> runAsync<T>(Future<T> Function() work) async {
    if (binding is LiveTestWidgetsFlutterBinding) return work();
    Object? error;
    StackTrace? stack;
    late T value;
    var done = false;
    await binding.runAsync(() async {
      try {
        value = await work();
        done = true;
      } catch (e, s) {
        error = e;
        stack = s;
      }
    });
    if (error != null) Error.throwWithStackTrace(error!, stack!);
    if (!done) throw TestError(TestErrorCode.engineFailure, 'asynchronous work did not complete');
    return value;
  }

  /// Pumps until no frame is scheduled and the tree is unchanged, at most [timeout].
  Future<void> settle({Duration? timeout}) async {
    final limit = timeout ?? settleTimeout;
    final start = now();
    await tester.pump();
    var last = _signature();
    var stable = 0;
    while (now().difference(start) < limit) {
      await tester.pump(const Duration(milliseconds: 50));
      final signature = _signature();
      // The screen has settled once what it lists stops changing; a ripple
      // or a spinner that changes no node does not hold it.
      if (signature == last) {
        stable += 1;
        if (stable >= 3) return;
      } else {
        stable = 0;
      }
      last = signature;
    }
  }

  // ------------------------------------------------------------ lifecycle

  /// Launches the app fresh: a new widget tree, state reset.
  Future<void> launch({bool clearState = false}) async {
    if (clearState) await launcher.clearState?.call();
    if (_launches > 0) {
      // Unmount the previous tree so no State survives into the new launch.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
    _launches += 1;
    if (launcher.builder != null) {
      await tester.pumpWidget(KeyedSubtree(key: ValueKey('e2e-launch-$_launches'), child: launcher.builder!()));
    } else if (launcher.main != null) {
      await launcher.main!();
    } else {
      throw TestError(TestErrorCode.invalidConfig, 'the target app declares neither builder nor main');
    }
    _open = true;
    await settle(timeout: const Duration(seconds: 10));
  }

  void requireOpen() {
    if (!_open) throw AgentError(AgentErrorCode.appNotOpen, 'the app is not open: call app.open() first');
  }

  /// Opens a deep link (or a route path) in the running app.
  Future<void> openLink(String link) async {
    requireOpen();
    await _navigationMessage(
      MethodCall('pushRouteInformation', {'location': Uri.parse(link).toString(), 'state': null}),
    );
    await settle();
  }

  /// The in-app back: the route's back button, else the system back.
  Future<void> back() async {
    requireOpen();
    await _navigationMessage(const MethodCall('popRoute'));
    await settle();
  }

  /// Delivers a message on the navigation channel as the platform would.
  Future<void> _navigationMessage(MethodCall call) async {
    final done = Completer<void>();
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.navigation.name,
      SystemChannels.navigation.codec.encodeMethodCall(call),
      (_) {
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future.timeout(const Duration(seconds: 5), onTimeout: () {});
  }

  // ------------------------------------------------------------- semantics

  SemanticsHandle? _semantics;

  void _ensureSemantics() {
    if (_rootSemantics() != null) return;
    _semantics ??= tester.ensureSemantics();
  }

  void dispose() {
    _semantics?.dispose();
    _semantics = null;
  }

  SemanticsNode? _rootSemantics() {
    for (final view in binding.renderViews) {
      final root = view.owner?.semanticsOwner?.rootSemanticsNode;
      if (root != null) return root;
    }
    return null;
  }

  ui.FlutterView get _view => tester.view;

  Size get viewport => _view.physicalSize / _view.devicePixelRatio;

  bool get keyboardVisible => _view.viewInsets.bottom > 0;

  String _signature() {
    final root = _rootSemantics();
    if (root == null) return '';
    final buffer = StringBuffer();
    void walk(SemanticsNode node) {
      final data = node.getSemanticsData();
      buffer
        ..write(node.id)
        ..write(data.label)
        ..write(data.value)
        ..write(data.flagsCollection.toStrings().join())
        ..write(data.rect.left.round())
        ..write(data.rect.top.round())
        ..write(data.transform?.getTranslation().y.round());
      node.visitChildren((child) {
        if (!child.isMergedIntoParent) walk(child);
        return true;
      });
    }

    walk(root);
    return buffer.toString();
  }

  /// Reads the screen.
  Future<Observation> observe({bool pixels = false}) async {
    _ensureSemantics();
    await tester.pump();
    final root = _rootSemantics();
    final size = viewport;
    if (root == null) {
      throw AgentError(AgentErrorCode.appUnreachable, 'no semantics tree: the app has not rendered');
    }
    final dpr = _view.devicePixelRatio;
    final screen = Offset.zero & size;
    final keyboardTop = size.height - _view.viewInsets.bottom / dpr;
    final rootRect = MatrixUtils.transformRect(root.transform ?? Matrix4.identity(), root.rect);
    final scale = (rootRect.width / size.width - dpr).abs() < 0.01 ? 1 / dpr : 1.0;
    final Matrix4 base = Matrix4.diagonal3Values(scale, scale, 1);

    List<SemanticNode> convert(SemanticsNode node, Matrix4 parent, {required bool parentHidden}) {
      final data = node.getSemanticsData();
      final transform = node.transform == null ? parent : (parent.clone()..multiply(node.transform!));
      final rect = MatrixUtils.transformRect(transform, data.rect);
      final flags = data.flagsCollection;
      final offscreen = !rect.overlaps(screen) || rect.isEmpty;
      final focused = flags.isFocused == Tristate.isTrue;
      final underKeyboard = keyboardVisible && rect.center.dy > keyboardTop && !focused;
      final hidden = parentHidden || flags.isHidden || offscreen || underKeyboard;
      final children = <SemanticNode>[];
      node.visitChildren((child) {
        if (!child.isMergedIntoParent) children.addAll(convert(child, transform, parentHidden: hidden));
        return true;
      });
      final converted = _toNode(node.id, data, rect, hidden, children);
      return converted == null ? children : [converted];
    }

    final children = <SemanticNode>[];
    root.visitChildren((child) {
      if (!child.isMergedIntoParent)
        children.addAll(convert(child, base * (root.transform ?? Matrix4.identity()), parentHidden: false));
      return true;
    });
    final tree = SemanticNode(id: 'n${root.id}', role: 'application', name: bundleId, rect: screen, children: children);
    final title = _screenTitle(tree);
    final location = [?bundleId, ?title].join(' / ');
    return Observation(
      revision: _revision(tree),
      root: tree,
      viewport: size,
      location: location.isEmpty ? null : location,
      keyboardVisible: keyboardVisible,
      pixels: pixels ? await screenshot() : null,
    );
  }

  static String _revision(SemanticNode root) {
    var hash = 0;
    for (final node in root.descendantsAndSelf) {
      hash = Object.hash(hash, node.id, node.role, node.name, node.value, node.hidden, node.states.length);
    }
    return 'r${(hash & 0xffffffff).toRadixString(16)}';
  }

  /// The title the screen shows: the label of the last visible route-naming node.
  static String? _screenTitle(SemanticNode root) {
    String? title;
    String? heading;
    for (final node in root.descendantsAndSelf) {
      if (!node.visible || (node.name ?? '').isEmpty) continue;
      if (node.attributes['namesRoute'] == 'true') title = node.name;
      // iOS app bars name no route; the screen's first heading stands in.
      if (node.role == 'heading' && heading == null) heading = node.name;
    }
    return title ?? heading;
  }

  SemanticNode? _toNode(int id, SemanticsData data, Rect rect, bool hidden, List<SemanticNode> children) {
    final flags = data.flagsCollection;
    final actions = <String>{
      if (data.hasAction(SemanticsAction.tap)) 'tap',
      if (data.hasAction(SemanticsAction.longPress)) 'longPress',
      if (data.hasAction(SemanticsAction.scrollUp)) 'scrollUp',
      if (data.hasAction(SemanticsAction.scrollDown)) 'scrollDown',
      if (data.hasAction(SemanticsAction.scrollLeft)) 'scrollLeft',
      if (data.hasAction(SemanticsAction.scrollRight)) 'scrollRight',
      if (data.hasAction(SemanticsAction.increase)) 'increase',
      if (data.hasAction(SemanticsAction.decrease)) 'decrease',
      if (data.hasAction(SemanticsAction.showOnScreen)) 'showOnScreen',
      if (data.hasAction(SemanticsAction.focus)) 'focus',
      if (data.hasAction(SemanticsAction.setText)) 'setText',
      if (data.hasAction(SemanticsAction.dismiss)) 'dismiss',
    };
    final role = _role(data, actions);
    // A text field merges its visible hint into its label on a line of its
    // own: the first line is the field's name, the rest its placeholder.
    final lines = data.label.split('\n').map(collapseText).where((l) => l.isNotEmpty).toList();
    final fieldHint = flags.isTextField && lines.length > 1 ? lines.sublist(1).join(' ') : '';
    final label = flags.isTextField && lines.isNotEmpty ? lines.first : collapseText(data.label);
    final tooltip = collapseText(data.tooltip);
    final hint = collapseText(data.hint).isNotEmpty ? collapseText(data.hint) : fieldHint;
    final name = label.isNotEmpty ? label : tooltip;
    final value = flags.isObscured ? null : data.value;
    final meaningful =
        role != null ||
        name.isNotEmpty ||
        (value ?? '').isNotEmpty ||
        data.identifier.isNotEmpty ||
        hint.isNotEmpty ||
        actions.any((a) => a == 'tap' || a == 'longPress' || a.startsWith('scroll'));
    if (!meaningful) return null;
    final states = <String, bool>{
      if (flags.isChecked == CheckedState.isTrue || flags.isToggled == Tristate.isTrue) 'checked': true,
      if (flags.isChecked == CheckedState.isFalse || flags.isToggled == Tristate.isFalse) 'checked': false,
      if (flags.isChecked == CheckedState.mixed) 'mixed': true,
      if (flags.isEnabled == Tristate.isFalse) 'disabled': true,
      if (flags.isSelected == Tristate.isTrue) 'selected': true,
      if (flags.isExpanded == Tristate.isTrue) 'expanded': true,
      if (flags.isExpanded == Tristate.isFalse) 'expanded': false,
      if (flags.isFocused == Tristate.isTrue) 'focused': true,
      if (hidden) 'hidden': true,
      if (flags.isObscured) 'secure': true,
      if (flags.isTextField) 'readonly': flags.isReadOnly,
      if (flags.isRequired == Tristate.isTrue) 'required': true,
    };
    final selection = data.textSelection;
    String? selected;
    if (!flags.isObscured && selection != null && !selection.isCollapsed && value != null) {
      final start = math.max(0, math.min(selection.start, value.length));
      final end = math.max(start, math.min(selection.end, value.length));
      selected = value.substring(start, end);
    }
    return SemanticNode(
      id: 'n$id',
      role: role,
      name: name.isEmpty ? null : name,
      text: label.isEmpty || flags.isTextField ? null : label,
      value: value == null || value.isEmpty ? null : value,
      selection: selected,
      testId: data.identifier.isEmpty ? null : data.identifier,
      inputPurpose: flags.isObscured
          ? InputPurpose.password
          : flags.isTextField
          ? InputPurpose.genericSecret
          : InputPurpose.none,
      states: states,
      level: data.headingLevel > 0 ? data.headingLevel : (flags.isHeader ? 1 : null),
      attributes: {
        if (hint.isNotEmpty) 'placeholder': hint,
        if (hint.isNotEmpty) 'hint': hint,
        if (tooltip.isNotEmpty) 'tooltip': tooltip,
        if (flags.namesRoute) 'namesRoute': 'true',
        if (data.linkUrl != null) 'href': data.linkUrl.toString(),
        if (data.maxValueLength != null) 'maxlength': '${data.maxValueLength}',
      },
      rect: rect,
      actions: actions,
      children: children,
    );
  }

  static String? _role(SemanticsData data, Set<String> actions) {
    final flags = data.flagsCollection;
    final fromRole = switch (data.role) {
      SemanticsRole.tab => 'tab',
      SemanticsRole.tabBar => 'tablist',
      SemanticsRole.tabPanel => 'tabpanel',
      SemanticsRole.dialog => 'dialog',
      SemanticsRole.alertDialog => 'alertdialog',
      SemanticsRole.table => 'table',
      SemanticsRole.cell => 'cell',
      SemanticsRole.row => 'row',
      SemanticsRole.columnHeader => 'columnheader',
      SemanticsRole.spinButton => 'spinbutton',
      SemanticsRole.comboBox => 'combobox',
      SemanticsRole.menuBar => 'menubar',
      SemanticsRole.menu => 'menu',
      SemanticsRole.menuItem => 'menuitem',
      SemanticsRole.menuItemCheckbox => 'menuitemcheckbox',
      SemanticsRole.menuItemRadio => 'menuitemradio',
      SemanticsRole.list => 'list',
      SemanticsRole.listItem => 'listitem',
      SemanticsRole.form => 'form',
      SemanticsRole.tooltip => 'tooltip',
      SemanticsRole.loadingSpinner => 'progressbar',
      SemanticsRole.progressBar => 'progressbar',
      SemanticsRole.radioGroup => 'radiogroup',
      SemanticsRole.status => 'status',
      SemanticsRole.alert => 'alert',
      _ => null,
    };
    if (fromRole != null) return fromRole;
    if (flags.isTextField) return data.inputType == SemanticsInputType.search ? 'searchbox' : 'textbox';
    if (flags.isSlider) return 'slider';
    if (flags.isChecked != CheckedState.none) return flags.isInMutuallyExclusiveGroup ? 'radio' : 'checkbox';
    if (flags.isToggled != Tristate.none) return 'switch';
    if (flags.isLink) return 'link';
    if (flags.isButton || flags.isKeyboardKey) return 'button';
    if (flags.isHeader) return 'heading';
    if (flags.isImage) return 'image';
    if (flags.isLiveRegion) return 'status';
    if (actions.contains('tap')) return 'button';
    if (actions.any((a) => a.startsWith('scroll'))) return 'scroll-area';
    if (data.label.isNotEmpty) return 'text';
    return null;
  }

  // ----------------------------------------------------------- pixels

  /// A PNG of the screen at logical scale.
  Future<Pixels?> screenshot({double? pixelRatio}) async {
    final view = binding.renderViews.firstOrNull;
    final layer = view?.debugLayer ?? _layerOf(view);
    if (view == null || layer is! OffsetLayer) return null;
    final size = viewport;
    final ratio = pixelRatio ?? 1.0;
    final image = await layer.toImage(Offset.zero & view.size, pixelRatio: ratio);
    try {
      final bytes = await runAsync(() async => image.toByteData(format: ui.ImageByteFormat.png));
      if (bytes == null) return null;
      return Pixels(
        png: bytes.buffer.asUint8List(),
        width: (size.width * ratio).round(),
        height: (size.height * ratio).round(),
        scale: ratio,
      );
    } finally {
      image.dispose();
    }
  }

  static ContainerLayer? _layerOf(RenderView? view) {
    if (view == null) return null;
    // `layer` is protected API on RenderObject; the render view owns a root
    // TransformLayer that is an OffsetLayer.
    // ignore: invalid_use_of_protected_member
    return view.layer;
  }

  // ---------------------------------------------------------- gestures

  Future<void> tapAt(Offset point) async {
    requireOpen();
    await tester.tapAt(point);
    await settle();
  }

  Future<void> doubleTapAt(Offset point) async {
    requireOpen();
    await tester.tapAt(point);
    await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 20));
    await tester.tapAt(point);
    await settle();
  }

  Future<void> multiTapAt(Offset point, int count) async {
    requireOpen();
    for (var i = 0; i < count; i++) {
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 60));
    }
    await settle();
  }

  Future<void> longPressAt(Offset point, {Duration? duration}) async {
    requireOpen();
    final gesture = await tester.startGesture(point);
    await tester.pump(duration ?? kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.up();
    await settle();
  }

  Future<void> dragFrom(Offset from, Offset to, {Duration duration = const Duration(milliseconds: 300)}) async {
    requireOpen();
    await tester.timedDragFrom(from, to - from, duration);
    await settle();
  }

  /// Swipes the content [direction] by [fraction] of the area; the content
  /// moves into view from that side (`down` shows what is below).
  Future<void> swipe(
    ScrollDirection direction, {
    Rect? within,
    Momentum momentum = Momentum.none,
    double fraction = 0.6,
  }) async {
    requireOpen();
    final area = within ?? (Offset.zero & viewport).deflate(24);
    final center = area.center;
    final dx = area.width * fraction / 2;
    final dy = area.height * fraction / 2;
    final (from, to) = switch (direction) {
      ScrollDirection.down => (center + Offset(0, dy), center - Offset(0, dy)),
      ScrollDirection.up => (center - Offset(0, dy), center + Offset(0, dy)),
      ScrollDirection.right => (center + Offset(dx, 0), center - Offset(dx, 0)),
      ScrollDirection.left => (center - Offset(dx, 0), center + Offset(dx, 0)),
    };
    if (momentum == Momentum.none) {
      final gesture = await tester.startGesture(from);
      const steps = 12;
      for (var i = 1; i <= steps; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / steps)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Hold before lifting so the scroll does not fling.
      await tester.pump(const Duration(milliseconds: 120));
      await gesture.up();
    } else {
      await tester.flingFrom(from, to - from, momentum == Momentum.fast ? 3000 : 1200);
    }
    await settle();
  }

  /// Performs a semantics action on a node by its id.
  Future<void> performAction(SemanticNode node, SemanticsAction action, [Object? args]) async {
    requireOpen();
    final id = int.tryParse(node.id.substring(1));
    final owner = binding.renderViews
        .map((v) => v.owner?.semanticsOwner)
        .firstWhere((o) => o != null, orElse: () => null);
    if (id == null || owner == null) {
      throw AgentError(AgentErrorCode.actionFailed, 'node ${node.id} has no semantics owner');
    }
    owner.performAction(id, action, args);
    await settle();
  }

  // ------------------------------------------------------------ keyboard

  EditableTextState? _editableAt(Offset? point) {
    final focus = FocusManager.instance.primaryFocus?.context;
    final focused = focus is StatefulElement && focus.state is EditableTextState
        ? focus.state as EditableTextState
        : focus?.findAncestorStateOfType<EditableTextState>();
    if (point == null) return focused;
    EditableTextState? best;
    double bestArea = double.infinity;
    for (final element in find.byType(EditableText, skipOffstage: false).evaluate()) {
      final box = element.renderObject;
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      // A field's semantics box covers its decoration; the editable is inside it.
      final hit = rect.inflate(48).contains(point);
      if (!hit) continue;
      final area = rect.width * rect.height + (rect.center - point).distanceSquared;
      if (area < bestArea) {
        bestArea = area;
        best = (element as StatefulElement).state as EditableTextState;
      }
    }
    return best ?? focused;
  }

  /// Focuses the field at [point] (by tapping it) and replaces its value.
  Future<void> fill(Offset point, String text) async {
    requireOpen();
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 50));
    final editable = _editableAt(point);
    if (editable == null) throw AgentError(AgentErrorCode.actionFailed, 'no text field accepts input at that point');
    _setValue(editable, text);
    await settle();
  }

  /// Types into whatever has focus: inserts at the caret, or replaces the value.
  Future<void> typeText(String text, {bool replace = false, Duration? delay}) async {
    requireOpen();
    final editable = _editableAt(null);
    if (editable == null) throw AgentError(AgentErrorCode.actionFailed, 'no focused text field to type into');
    if (delay == null) {
      final current = editable.textEditingValue;
      _setValue(editable, replace ? text : _insert(current, text));
    } else {
      if (replace) _setValue(editable, '');
      for (final char in text.characters) {
        _setValue(editable, _insert(editable.textEditingValue, char));
        await tester.pump(delay);
      }
    }
    await settle();
  }

  static String _insert(TextEditingValue value, String text) {
    final selection = value.selection;
    if (!selection.isValid) return value.text + text;
    return value.text.replaceRange(selection.start, selection.end, text);
  }

  void _setValue(EditableTextState editable, String text) {
    final formatted =
        editable.widget.inputFormatters?.fold<TextEditingValue>(
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          ),
          (value, formatter) => formatter.formatEditUpdate(editable.textEditingValue, value),
        ) ??
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
    editable.userUpdateTextEditingValue(formatted, SelectionChangedCause.keyboard);
  }

  /// Sends a key: `Enter` submits the focused field; others go as key events.
  Future<void> pressKey(String key) async {
    requireOpen();
    final normalized = key.trim();
    final editable = _editableAt(null);
    if (editable != null && (normalized == 'Enter' || normalized == 'Return')) {
      editable.performAction(
        editable.widget.textInputAction ??
            (editable.widget.maxLines == 1 ? TextInputAction.done : TextInputAction.newline),
      );
      await settle();
      return;
    }
    if (editable != null && normalized == 'Backspace') {
      final value = editable.textEditingValue;
      final selection = value.selection;
      if (selection.isValid && value.text.isNotEmpty) {
        final start = selection.isCollapsed ? math.max(0, selection.start - 1) : selection.start;
        final text = value.text.replaceRange(start, selection.end, '');
        editable.userUpdateTextEditingValue(
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: start),
          ),
          SelectionChangedCause.keyboard,
        );
      }
      await settle();
      return;
    }
    final parts = normalized.split('+');
    final modifiers = parts.sublist(0, parts.length - 1).map(_logicalKey).whereType<LogicalKeyboardKey>().toList();
    final main = _logicalKey(parts.last);
    if (main == null) throw AgentError(AgentErrorCode.automationUnsupported, 'unknown key "$key"');
    for (final m in modifiers) {
      await tester.sendKeyDownEvent(m);
    }
    await tester.sendKeyEvent(main);
    for (final m in modifiers.reversed) {
      await tester.sendKeyUpEvent(m);
    }
    if (normalized == 'Escape' || normalized == 'Back') await _navigationMessage(const MethodCall('popRoute'));
    await settle();
  }

  static LogicalKeyboardKey? _logicalKey(String name) {
    final key = name.trim();
    const named = <String, LogicalKeyboardKey>{};
    final table = {
      ...named,
      'enter': LogicalKeyboardKey.enter,
      'return': LogicalKeyboardKey.enter,
      'tab': LogicalKeyboardKey.tab,
      'escape': LogicalKeyboardKey.escape,
      'esc': LogicalKeyboardKey.escape,
      'backspace': LogicalKeyboardKey.backspace,
      'delete': LogicalKeyboardKey.delete,
      'space': LogicalKeyboardKey.space,
      ' ': LogicalKeyboardKey.space,
      'arrowup': LogicalKeyboardKey.arrowUp,
      'arrowdown': LogicalKeyboardKey.arrowDown,
      'arrowleft': LogicalKeyboardKey.arrowLeft,
      'arrowright': LogicalKeyboardKey.arrowRight,
      'home': LogicalKeyboardKey.home,
      'end': LogicalKeyboardKey.end,
      'pageup': LogicalKeyboardKey.pageUp,
      'pagedown': LogicalKeyboardKey.pageDown,
      'shift': LogicalKeyboardKey.shift,
      'control': LogicalKeyboardKey.control,
      'ctrl': LogicalKeyboardKey.control,
      'alt': LogicalKeyboardKey.alt,
      'meta': LogicalKeyboardKey.meta,
      'controlormeta': defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.meta
          : LogicalKeyboardKey.control,
    };
    final found = table[key.toLowerCase()];
    if (found != null) return found;
    if (key.length == 1) {
      final code = key.toLowerCase().codeUnitAt(0);
      return LogicalKeyboardKey.findKeyByKeyId(code) ?? LogicalKeyboardKey(code);
    }
    return null;
  }

  Future<void> dismissKeyboard() async {
    requireOpen();
    FocusManager.instance.primaryFocus?.unfocus();
    await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    await settle();
  }

  Future<void> unfocus() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await settle();
  }

  // ---------------------------------------------------------- device

  void setAppearance(Brightness brightness) {
    binding.platformDispatcher.platformBrightnessTestValue = brightness;
  }

  void setTextScale(double factor) {
    binding.platformDispatcher.textScaleFactorTestValue = factor;
  }

  void setLocale(Locale locale) {
    binding.platformDispatcher.localeTestValue = locale;
    binding.platformDispatcher.localesTestValue = [locale];
  }

  void resetDeviceSettings() {
    binding.platformDispatcher.clearPlatformBrightnessTestValue();
    binding.platformDispatcher.clearTextScaleFactorTestValue();
    binding.platformDispatcher.clearLocaleTestValue();
    binding.platformDispatcher.clearLocalesTestValue();
  }
}
