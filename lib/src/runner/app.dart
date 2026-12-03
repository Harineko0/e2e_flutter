/// The `app` and `device` fixtures.
library;

import 'dart:ui';

import '../config.dart';
import '../errors.dart';
import '../locator/locator.dart' show saveScreenshot;
import 'attempt.dart';

/// App lifecycle: open, restart, clear state, back, screenshot.
final class App {
  App(this._attempt);
  final Attempt _attempt;

  TargetApp get _target => _attempt.target.app;

  /// Always null on a device target: the app has no URL.
  String? get baseUrl => null;

  /// Launches the app fresh. With [path] it then opens the path: joined to
  /// `linkBase` as a deep link, else pushed as a route (`/orders/42`).
  Future<void> open([String? path]) => _attempt.step('app.open', path ?? _target.bundleId ?? 'app', (_) async {
    await _attempt.engine.launch();
    if (path != null) await _attempt.engine.openLink(_link(path));
  });

  String _link(String path) {
    final base = _target.linkBase;
    if (base == null) return path;
    for (final scheme in const ['file:', 'data:', 'javascript:', 'blob:']) {
      if (base.startsWith(scheme)) throw TestError(TestErrorCode.invalidConfig, 'linkBase may not be a $scheme URL');
    }
    final joined = base.endsWith('/') && path.startsWith('/') ? base + path.substring(1) : base + path;
    return joined;
  }

  /// Recreates the app while keeping persisted state.
  Future<void> restart() => _attempt.step('app.restart', _target.bundleId ?? 'app', (_) => _attempt.engine.launch());

  /// Clears persisted state (through `TargetApp.clearState`), then relaunches.
  Future<void> clearState() => _attempt.step('app.clearState', _target.bundleId ?? 'app', (_) async {
    if (_target.clearState == null) {
      throw TestError(
        TestErrorCode.unsupportedCapability,
        'app.clearState() needs TargetApp(clearState: ...) to clear the app\'s data',
      );
    }
    await _attempt.engine.launch(clearState: true);
  });

  /// The in-app back once.
  Future<void> back() => _attempt.step('app.back', '', (_) => _attempt.engine.back());

  /// A screenshot of the screen; returns its path.
  Future<String> screenshot([String? label]) =>
      _attempt.step('app.screenshot', label ?? '', (_) => saveScreenshot(_attempt, label ?? 'screenshot'));

  Future<void> startRecording({String? name}) async => throw TestError(
    TestErrorCode.unsupportedCapability,
    'screen recording is not supported in-process; record with the platform tools',
  );

  Future<List<String>> stopRecording() async =>
      throw TestError(TestErrorCode.unsupportedCapability, 'screen recording is not supported in-process');
}

/// Device settings without a model call. Each call is a `device.<method>` step.
/// In-process, the settings apply to the app under test, not the whole device.
final class Device {
  Device(this._attempt);
  final Attempt _attempt;

  String get platform => _attempt.platform;

  /// `light` or `dark`.
  Future<void> setAppearance(String appearance) => _attempt.step('device.setAppearance', appearance, (_) async {
    final brightness = switch (appearance) {
      'dark' => Brightness.dark,
      'light' => Brightness.light,
      _ => throw TestError(TestErrorCode.invalidArgument, 'appearance is light or dark'),
    };
    _attempt.engine.setAppearance(brightness);
    await _attempt.engine.settle();
  });

  /// The system text size, as a scale factor (1.0 is the default).
  Future<void> setTextScale(double factor) => _attempt.step('device.setTextScale', '$factor', (_) async {
    if (factor <= 0) throw TestError(TestErrorCode.invalidArgument, 'the text scale must be positive');
    _attempt.engine.setTextScale(factor);
    await _attempt.engine.settle();
  });

  /// The locale the app sees: `fr_FR`, `ja`.
  Future<void> setLocale(String locale) => _attempt.step('device.setLocale', locale, (_) async {
    final parts = locale.split(RegExp('[-_]'));
    _attempt.engine.setLocale(Locale(parts.first, parts.length > 1 ? parts[1] : null));
    await _attempt.engine.settle();
  });

  /// Opens a deep link into the running app.
  Future<void> openLink(String url) => _attempt.step('device.openLink', url, (_) => _attempt.engine.openLink(url));

  Future<void> dismissKeyboard() =>
      _attempt.step('device.dismissKeyboard', '', (_) => _attempt.engine.dismissKeyboard());

  /// The system back.
  Future<void> back() => _attempt.step('device.back', '', (_) => _attempt.engine.back());

  /// Puts back every setting this fixture changed.
  void reset() => _attempt.engine.resetDeviceSettings();

  Future<void> setNetwork(String state) async => throw TestError(
    TestErrorCode.unsupportedCapability,
    'device.setNetwork needs control of the device; the in-process engine cannot change it',
  );

  /// The [WidgetTester] of the attempt, for anything the fixture does not
  /// cover. Unstable: calls are not steps and the cache does not replay them.
  Object get unstableRaw => _attempt.engine.tester;
}
