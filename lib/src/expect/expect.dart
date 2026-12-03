/// `expect`: value matchers, locator matchers that retry, `expect.poll`,
/// `expect.soft`, `expect(fn).toPass()`, and the asymmetric matchers.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Offset;

import '../engine/node.dart';
import '../errors.dart';
import '../locator/locator.dart';
import '../locator/query.dart';
import '../request.dart';
import '../runner/attempt.dart';
import '../schema.dart';
import 'equality.dart';

export 'equality.dart' show AsymmetricMatcher;

/// The `expect` entry: `expect(actual)`, `expect.poll`, `expect.soft`, and
/// the asymmetric matchers.
final class Expect {
  const Expect._();

  /// The matchers for [actual]: a [Locator], [Screen], function, or value.
  /// [message] opens each failure.
  Expectation<T> call<T>(T actual, [String? message]) => Expectation<T>._(actual, message: message);

  /// The same matchers, but a failure is kept on the running attempt instead
  /// of thrown, and the body runs on.
  Expectation<T> soft<T>(T actual, [String? message]) => Expectation<T>._(actual, message: message, soft: true);

  /// Re-reads a value until the chosen matcher holds or [timeout] passes.
  PollExpectation<T> poll<T>(
    FutureOr<T> Function() read, {
    Duration timeout = const Duration(seconds: 5),
    List<Duration> intervals = pollIntervals,
    String? message,
  }) => PollExpectation<T>._(read, timeout, intervals, message, false);

  /// Matches an instance of [T].
  AsymmetricMatcher any<T>() => AnyOf<T>();

  /// Matches anything but null.
  AsymmetricMatcher anything() => const Anything();
  AsymmetricMatcher objectContaining(Map<Object?, Object?> sample) => ObjectContaining(sample);
  AsymmetricMatcher arrayContaining(List<Object?> sample) => ArrayContaining(sample);
  AsymmetricMatcher stringContaining(String sample) => StringContaining(sample);
  AsymmetricMatcher stringMatching(Object sample) =>
      StringMatching(sample is RegExp ? sample : RegExp(sample as String));
}

const expect = Expect._();

AgentError _failure(String message) =>
    AgentError(AgentErrorCode.assertionFailed, message, status: StepVerdictStatus.failed);

String show(Object? value) {
  final text = switch (value) {
    null => 'null',
    String() => '"$value"',
    RegExp() => '/${value.pattern}/${value.isCaseSensitive ? '' : 'i'}',
    _ => '$value',
  };
  return text.length > 400 ? '${text.substring(0, 400)}…' : text;
}

/// The matchers of one `expect(actual)` call.
final class Expectation<T> {
  Expectation._(this.actual, {this.message, this.soft = false, this.negated = false});

  final T actual;
  final String? message;
  final bool soft;
  final bool negated;

  /// Inverts the matcher.
  Expectation<T> get not => Expectation<T>._(actual, message: message, soft: soft, negated: !negated);

  String get _prefix => message == null ? '' : '$message\n';
  String get _not => negated ? '.not' : '';

  void _keepOrThrow(AgentError error) {
    if (!soft) throw error;
    final attempt = Attempt.current;
    if (attempt == null || attempt.inCleanup) throw error;
    attempt.softFailures.add(error);
  }

  void _value(String matcher, bool pass, String Function() detail) {
    if (pass != negated) return;
    _keepOrThrow(_failure('${_prefix}expect(received)$_not.$matcher\n${detail()}'));
  }

  // ------------------------------------------------------------ values

  /// Identity for objects, equality for numbers, strings, and booleans.
  void toBe(Object? expected) => _value(
    'toBe(${show(expected)})',
    identical(actual, expected) || (_primitive(actual) && actual == expected),
    () => 'Expected: ${negated ? 'not ' : ''}${show(expected)}\nReceived: ${show(actual)}',
  );

  static bool _primitive(Object? value) =>
      value is num || value is String || value is bool || value == null || value is Enum;

  /// Recursive structural equality.
  void toEqual(Object? expected) => _value(
    'toEqual(…)',
    deepEquals(actual, expected),
    () => 'Expected: ${negated ? 'not ' : ''}${show(expected)}\nReceived: ${show(actual)}',
  );

  /// Every property of [expected] matches recursively; extra properties are fine.
  void toMatchObject(Object expected) => _value(
    'toMatchObject(…)',
    matchesObject(actual, expected),
    () => 'Expected to ${negated ? 'not ' : ''}match: ${show(expected)}\nReceived: ${show(actual)}',
  );

  void toBeTruthy() => _value('toBeTruthy()', truthy(actual), () => 'Received: ${show(actual)}');
  void toBeFalsy() => _value('toBeFalsy()', !truthy(actual), () => 'Received: ${show(actual)}');
  void toBeNull() => _value('toBeNull()', actual == null, () => 'Received: ${show(actual)}');

  /// Any value but null.
  void toBeDefined() => _value('toBeDefined()', actual != null, () => 'Received: ${show(actual)}');

  void toHaveLength(int expected) {
    final length = switch (actual) {
      String(:final length) => length,
      Iterable(:final length) => length,
      Map(:final length) => length,
      _ => null,
    };
    if (length == null)
      throw TestError(
        TestErrorCode.invalidArgument,
        'toHaveLength needs a String, Iterable, or Map, got ${actual.runtimeType}',
      );
    _value('toHaveLength($expected)', length == expected, () => 'Expected length: $expected\nReceived length: $length');
  }

  /// The property at [path] (`'user.address.city'` or a list of keys) exists;
  /// with [expected], equals it.
  void toHaveProperty(Object path, [Object? expected = _unset]) {
    final keys = path is String ? path.split('.') : (path as List).cast<Object>();
    final (found, value) = propertyAt(actual, keys);
    final pass = found && (identical(expected, _unset) || deepEquals(value, expected));
    _value(
      'toHaveProperty(${show(path)})',
      pass,
      () => found
          ? 'Expected: ${show(expected)}\nReceived: ${show(value)}'
          : 'No property at ${show(path)} in ${show(actual)}',
    );
  }

  static const _unset = Object();

  /// String or collection containment.
  void toContain(Object? expected) {
    final pass = switch (actual) {
      String() when expected is String => (actual as String).contains(expected),
      Iterable() => (actual as Iterable).any((item) => deepEquals(item, expected)),
      Map() => (actual as Map).containsKey(expected),
      _ => throw TestError(
        TestErrorCode.invalidArgument,
        'toContain needs a String or a collection, got ${actual.runtimeType}',
      ),
    };
    _value('toContain(${show(expected)})', pass, () => 'Received: ${show(actual)}');
  }

  void toMatch(Object pattern) {
    final value = actual;
    if (value is! String)
      throw TestError(TestErrorCode.invalidArgument, 'toMatch needs a String, got ${value.runtimeType}');
    final pass = pattern is RegExp ? pattern.hasMatch(value) : value.contains(pattern as String);
    _value('toMatch(${show(pattern)})', pass, () => 'Received: ${show(value)}');
  }

  num _number(String matcher) {
    final value = actual;
    if (value is! num)
      throw TestError(TestErrorCode.invalidArgument, '$matcher needs a number, got ${value.runtimeType}');
    return value;
  }

  void toBeGreaterThan(num expected) =>
      _value('toBeGreaterThan($expected)', _number('toBeGreaterThan') > expected, () => 'Received: $actual');
  void toBeGreaterThanOrEqual(num expected) => _value(
    'toBeGreaterThanOrEqual($expected)',
    _number('toBeGreaterThanOrEqual') >= expected,
    () => 'Received: $actual',
  );
  void toBeLessThan(num expected) =>
      _value('toBeLessThan($expected)', _number('toBeLessThan') < expected, () => 'Received: $actual');
  void toBeLessThanOrEqual(num expected) =>
      _value('toBeLessThanOrEqual($expected)', _number('toBeLessThanOrEqual') <= expected, () => 'Received: $actual');

  /// Within `10 ** -digits / 2` of [expected].
  void toBeCloseTo(num expected, [int digits = 2]) => _value(
    'toBeCloseTo($expected, $digits)',
    (_number('toBeCloseTo') - expected).abs() < math.pow(10, -digits) / 2,
    () => 'Received: $actual',
  );

  /// The value passes [schema]; returns the schema's output.
  S toMatchSchema<S>(Schema<S> schema) {
    final result = schema.validate(actual);
    switch (result) {
      case SchemaSuccess(:final value):
        _value('toMatchSchema(…)', true, () => '');
        return value;
      case SchemaFailure(:final issues):
        _value('toMatchSchema(…)', false, () => issues.join('\n'));
        if (negated) return actual as S;
        throw _failure('${_prefix}expect(received).toMatchSchema(…)\n${issues.join('\n')}');
    }
  }

  /// A [WebResponse] with a 2xx status.
  void toBeOK() {
    final response = actual;
    if (response is! WebResponse) throw TestError(TestErrorCode.invalidArgument, 'toBeOK needs a WebResponse');
    _value(
      'toBeOK()',
      response.status >= 200 && response.status < 300,
      () => 'Received status ${response.status} from ${Uri.parse(response.url).replace(query: '').toString()}',
    );
  }

  // ------------------------------------------------------------ toPass

  /// Retries the function until its assertions pass or [timeout] runs out.
  Future<void> toPass({Duration? timeout, List<Duration>? intervals}) async {
    final body = actual;
    if (body is! Function) throw TestError(TestErrorCode.invalidArgument, 'toPass needs a function');
    final attempt = Attempt.require('expect(fn).toPass');
    final engine = attempt.engine;
    final budget = timeout ?? attempt.config.toPassTimeout;
    final deadline = budget == null ? attempt.deadline : engine.now().add(attempt.bounded(budget));
    final pauses = intervals ?? attempt.config.toPassIntervals;
    var tries = 0;
    Object? last;
    while (true) {
      try {
        await (body as dynamic)();
        if (!negated) return;
        last = null;
      } on AgentError catch (error) {
        if (negated) return;
        last = error;
      }
      if (!engine.now().isBefore(deadline)) {
        _keepOrThrow(
          _failure('${_prefix}expect(fn)$_not.toPass() timed out after $tries retries${last == null ? '' : '\n$last'}'),
        );
        return;
      }
      await engine.wait(pollDelay(tries++, pauses));
    }
  }

  // ------------------------------------------------------------ locators

  Locator get _locator {
    final value = actual;
    if (value is Locator) return value;
    throw TestError(TestErrorCode.invalidArgument, 'this matcher needs a Locator, got ${value.runtimeType}');
  }

  /// Retries [check] on fresh reads until it holds (or, negated, until its
  /// inverse has held for 1000 ms) or the assertion budget runs out.
  Future<void> _retry(
    String matcher,
    Duration? timeout,
    ({bool pass, String received}) Function(List<SemanticNode> matches) check, {
    bool single = true,
    String expected = '',
  }) async {
    final locator = _locator;
    final attempt = Attempt.require('expect(locator).$matcher');
    final title = '${locator.toString()}$_not.$matcher';
    await attempt.step('expect', title, (_) async {
      final engine = attempt.engine;
      final budget = attempt.bounded(timeout ?? attempt.config.assertionTimeout);
      final deadline = engine.now().add(budget);
      DateTime? heldSince;
      var tries = 0;
      var received = '';
      while (true) {
        final observation = await engine.observe();
        final matches = locator.expression.resolve(observation.root);
        if (single && matches.length > 1) {
          _keepOrThrow(
            AgentError(
              AgentErrorCode.locatorAmbiguous,
              '$_prefix$locator matched ${matches.length} nodes; use filter(), first(), or nth() to find one',
            ),
          );
          return;
        }
        final result = check(matches);
        received = result.received;
        final now = engine.now();
        if (result.pass != negated) {
          if (!negated) return;
          heldSince ??= now;
          if (now.difference(heldSince) >= const Duration(seconds: 1) || !now.isBefore(deadline)) return;
        } else {
          heldSince = null;
        }
        if (!now.isBefore(deadline)) break;
        await engine.wait(negated && heldSince != null ? const Duration(milliseconds: 250) : pollDelay(tries++));
      }
      _keepOrThrow(
        _failure(
          [
            '${_prefix}expect(locator)$_not.$matcher failed',
            'Locator: $locator',
            if (expected.isNotEmpty) 'Expected: ${negated ? 'not ' : ''}$expected',
            'Received: $received',
            'Timeout: ${budget.inMilliseconds}ms',
          ].join('\n'),
        ),
      );
    });
  }

  static String _stateOf(List<SemanticNode> matches, String Function(SemanticNode node) describe) =>
      matches.isEmpty ? '<no match>' : describe(matches.single);

  ({bool pass, String received}) _state(
    List<SemanticNode> matches,
    bool Function(SemanticNode node) test,
    String yes,
    String no,
  ) => (pass: matches.length == 1 && test(matches.single), received: _stateOf(matches, (n) => test(n) ? yes : no));

  Future<void> toBeVisible({bool visible = true, Duration? timeout}) => visible
      ? _retry('toBeVisible()', timeout, (m) => _state(m, (n) => n.visible, 'visible', 'hidden'), expected: 'visible')
      : toBeHidden(timeout: timeout);

  Future<void> toBeHidden({Duration? timeout}) => _retry(
    'toBeHidden()',
    timeout,
    (m) => (
      pass: m.isEmpty || m.every((n) => n.hidden),
      received: m.isEmpty ? '<no match>' : (m.first.hidden ? 'hidden' : 'visible'),
    ),
    expected: 'hidden',
  );

  Future<void> toBeInViewport({double ratio = 0, Duration? timeout}) {
    final attempt = Attempt.require('expect(locator).toBeInViewport');
    final screen = Offset.zero & attempt.engine.viewport;
    return _retry('toBeInViewport()', timeout, (m) {
      if (m.isEmpty || m.single.rect == null) return (pass: false, received: '<no match>');
      final rect = m.single.rect!;
      final area = rect.width * rect.height;
      final inside = rect.intersect(screen);
      final share = area <= 0 || inside.isEmpty ? 0.0 : inside.width * inside.height / area;
      return (pass: share > 0 && share >= ratio, received: '${(share * 100).toStringAsFixed(0)}% in the viewport');
    }, expected: ratio == 0 ? 'in the viewport' : '${(ratio * 100).toStringAsFixed(0)}% in the viewport');
  }

  Future<void> toBeAttached({bool attached = true, Duration? timeout}) => _retry(
    'toBeAttached()',
    timeout,
    (m) => (pass: attached ? m.length == 1 : m.isEmpty, received: '${m.length} match(es)'),
    single: attached,
    expected: attached ? 'one match' : 'no match',
  );

  Future<void> toBeEnabled({bool enabled = true, Duration? timeout}) => _retry(
    'toBeEnabled()',
    timeout,
    (m) => _state(m, (n) => !n.disabled == enabled, enabled ? 'enabled' : 'disabled', enabled ? 'disabled' : 'enabled'),
    expected: enabled ? 'enabled' : 'disabled',
  );

  Future<void> toBeDisabled({Duration? timeout}) => toBeEnabled(enabled: false, timeout: timeout);

  Future<void> toBeEditable({bool editable = true, Duration? timeout}) => _retry('toBeEditable()', timeout, (m) {
    if (m.length != 1) return (pass: false, received: '<no match>');
    final node = m.single;
    if (!node.states.containsKey('readonly')) return (pass: false, received: '${node.role} has no editable state');
    final isEditable = !node.disabled && node.states['readonly'] != true;
    return (pass: isEditable == editable, received: isEditable ? 'editable' : 'read-only');
  }, expected: editable ? 'editable' : 'read-only');

  Future<void> toBeChecked({bool checked = true, Duration? timeout}) => _retry('toBeChecked()', timeout, (m) {
    if (m.length != 1) return (pass: false, received: '<no match>');
    final state = m.single.states['checked'];
    if (state == null) return (pass: false, received: '${m.single.role} has no checked state');
    return (pass: state == checked, received: state ? 'checked' : 'unchecked');
  }, expected: checked ? 'checked' : 'unchecked');

  Future<void> toBeSelected({Duration? timeout}) => _retry(
    'toBeSelected()',
    timeout,
    (m) => _state(m, (n) => n.states['selected'] == true, 'selected', 'not selected'),
    expected: 'selected',
  );

  Future<void> toBeExpanded({Duration? timeout}) => _retry(
    'toBeExpanded()',
    timeout,
    (m) => _state(m, (n) => n.states['expanded'] == true, 'expanded', 'collapsed'),
    expected: 'expanded',
  );

  Future<void> toBeFocused({Duration? timeout}) => _retry(
    'toBeFocused()',
    timeout,
    (m) => _state(m, (n) => n.states['focused'] == true, 'focused', 'not focused'),
    expected: 'focused',
  );

  Future<void> toBeEmpty({Duration? timeout}) => _retry('toBeEmpty()', timeout, (m) {
    if (m.length != 1) return (pass: false, received: '<no match>');
    final node = m.single;
    if (node.secure) throw AgentError(AgentErrorCode.policyDenied, 'toBeEmpty is denied on a secure field');
    final empty = node.isTextField ? (node.value ?? '').isEmpty : node.subtreeText.isEmpty;
    return (pass: empty, received: empty ? 'empty' : show(node.isTextField ? node.value : node.subtreeText));
  }, expected: 'empty');

  /// Exact normalized text; a list waits for that many matches, each with its entry's text.
  Future<void> toHaveText(Object expected, {bool? ignoreCase, Duration? timeout}) =>
      _textMatcher('toHaveText', expected, ignoreCase, timeout, contain: false);

  /// Contained normalized text; a list waits for each entry in a distinct match, in order.
  Future<void> toContainText(Object expected, {bool? ignoreCase, Duration? timeout}) =>
      _textMatcher('toContainText', expected, ignoreCase, timeout, contain: true);

  Future<void> _textMatcher(
    String name,
    Object expected,
    bool? ignoreCase,
    Duration? timeout, {
    required bool contain,
  }) {
    TextPattern pattern(Object e) {
      if (e is RegExp) return textPattern(e, ignoreCase: ignoreCase);
      if (contain)
        return TextPattern(
          ignoreCase == true
              ? RegExp(RegExp.escape(collapseText(e as String)), caseSensitive: false)
              : RegExp(RegExp.escape(collapseText(e as String))),
        );
      return textPattern(e, ignoreCase: ignoreCase);
    }

    String textOf(SemanticNode node) {
      if (node.secure) throw AgentError(AgentErrorCode.policyDenied, '$name is denied on a secure field');
      return node.subtreeText;
    }

    if (expected is List) {
      final patterns = expected.cast<Object>().map(pattern).toList();
      return _retry(
        '$name(${show(expected)})',
        timeout,
        (m) {
          final texts = m.map(textOf).toList();
          bool pass;
          if (contain) {
            var i = 0;
            for (final text in texts) {
              if (i < patterns.length && patterns[i].matches(text)) i++;
            }
            pass = i == patterns.length;
          } else {
            pass =
                texts.length == patterns.length &&
                [for (var i = 0; i < texts.length; i++) patterns[i].matches(texts[i])].every((b) => b);
          }
          return (pass: pass, received: show(texts));
        },
        single: false,
        expected: show(expected),
      );
    }
    final one = pattern(expected);
    return _retry('$name(${show(expected)})', timeout, (m) {
      if (m.length != 1) return (pass: false, received: '<no match>');
      final text = textOf(m.single);
      return (pass: one.matches(text), received: show(text));
    }, expected: show(expected));
  }

  Future<void> toHaveValue(Object expected, {Duration? timeout}) =>
      _retry('toHaveValue(${show(expected)})', timeout, (m) {
        if (m.length != 1) return (pass: false, received: '<no match>');
        final node = m.single;
        if (node.secure) throw AgentError(AgentErrorCode.policyDenied, 'toHaveValue is denied on a secure field');
        final value = node.value ?? '';
        final pass = expected is RegExp ? expected.hasMatch(value) : value == expected;
        return (pass: pass, received: show(value));
      }, expected: show(expected));

  Future<void> toHaveAttribute(String name, [Object? value, bool? ignoreCase, Duration? timeout]) =>
      _retry('toHaveAttribute(${show(name)}${value == null ? '' : ', ${show(value)}'})', timeout, (m) {
        if (m.length != 1) return (pass: false, received: '<no match>');
        final actualValue = m.single.attributes[name];
        if (value == null)
          return (pass: actualValue != null, received: actualValue == null ? 'absent' : show(actualValue));
        return (pass: textPattern(value, ignoreCase: ignoreCase).matches(actualValue), received: show(actualValue));
      }, expected: value == null ? 'present' : show(value));

  Future<void> toHaveCount(int expected, {Duration? timeout}) => _retry(
    'toHaveCount($expected)',
    timeout,
    (m) => (pass: m.length == expected, received: '${m.length}'),
    single: false,
    expected: '$expected',
  );

  Future<void> toHaveAccessibleName(Object expected, {bool? ignoreCase, Duration? timeout}) =>
      _retry('toHaveAccessibleName(${show(expected)})', timeout, (m) {
        if (m.length != 1) return (pass: false, received: '<no match>');
        return (
          pass: textPattern(expected, ignoreCase: ignoreCase).matches(m.single.name ?? ''),
          received: show(m.single.name),
        );
      }, expected: show(expected));

  Future<void> toHaveRole(String role, {Duration? timeout}) {
    final canonical = canonicalRole(role);
    return _retry('toHaveRole(${show(role)})', timeout, (m) {
      if (m.length != 1) return (pass: false, received: '<no match>');
      return (pass: m.single.role == canonical, received: show(m.single.role));
    }, expected: show(canonical));
  }

  /// Screenshot comparison is not part of this port yet.
  Future<void> toHaveScreenshot([String? name]) async => throw TestError(
    TestErrorCode.unsupportedCapability,
    'toHaveScreenshot is not supported by the Flutter engine; use matchesGoldenFile from flutter_test',
  );
}

/// `expect.poll(read)`: every value matcher, each resolving once a re-read passes.
final class PollExpectation<T> {
  PollExpectation._(this._read, this._timeout, this._intervals, this._message, this._negated);

  final FutureOr<T> Function() _read;
  final Duration _timeout;
  final List<Duration> _intervals;
  final String? _message;
  final bool _negated;

  PollExpectation<T> get not => PollExpectation<T>._(_read, _timeout, _intervals, _message, !_negated);

  Future<R?> _poll<R>(String matcher, R Function(Expectation<T> expectation) check) async {
    final attempt = Attempt.require('expect.poll');
    return attempt.step('expect.poll', '${_negated ? 'not.' : ''}$matcher', (_) async {
      final engine = attempt.engine;
      final deadline = engine.now().add(attempt.bounded(_timeout));
      var tries = 0;
      AgentError? last;
      while (true) {
        final value = await _read();
        final expectation = Expectation<T>._(value, message: _message, negated: _negated);
        try {
          return check(expectation);
        } on AgentError catch (error) {
          if (error.code != AgentErrorCode.assertionFailed) rethrow;
          last = error;
        }
        if (!engine.now().isBefore(deadline)) {
          throw _failure(
            'expect.poll timed out after ${_timeout.inMilliseconds}ms${_message == null ? '' : '\n$_message'}\n${last.message}',
          );
        }
        await engine.wait(pollDelay(tries++, _intervals));
      }
    });
  }

  Future<void> toBe(Object? expected) => _poll('toBe', (e) => e.toBe(expected));
  Future<void> toEqual(Object? expected) => _poll('toEqual', (e) => e.toEqual(expected));
  Future<void> toMatchObject(Object expected) => _poll('toMatchObject', (e) => e.toMatchObject(expected));
  Future<void> toBeTruthy() => _poll('toBeTruthy', (e) => e.toBeTruthy());
  Future<void> toBeFalsy() => _poll('toBeFalsy', (e) => e.toBeFalsy());
  Future<void> toBeNull() => _poll('toBeNull', (e) => e.toBeNull());
  Future<void> toBeDefined() => _poll('toBeDefined', (e) => e.toBeDefined());
  Future<void> toHaveLength(int expected) => _poll('toHaveLength', (e) => e.toHaveLength(expected));
  Future<void> toHaveProperty(Object path, [Object? expected = Expectation._unset]) =>
      _poll('toHaveProperty', (e) => e.toHaveProperty(path, expected));
  Future<void> toContain(Object? expected) => _poll('toContain', (e) => e.toContain(expected));
  Future<void> toMatch(Object pattern) => _poll('toMatch', (e) => e.toMatch(pattern));
  Future<void> toBeGreaterThan(num expected) => _poll('toBeGreaterThan', (e) => e.toBeGreaterThan(expected));
  Future<void> toBeGreaterThanOrEqual(num expected) =>
      _poll('toBeGreaterThanOrEqual', (e) => e.toBeGreaterThanOrEqual(expected));
  Future<void> toBeLessThan(num expected) => _poll('toBeLessThan', (e) => e.toBeLessThan(expected));
  Future<void> toBeLessThanOrEqual(num expected) =>
      _poll('toBeLessThanOrEqual', (e) => e.toBeLessThanOrEqual(expected));
  Future<void> toBeCloseTo(num expected, [int digits = 2]) =>
      _poll('toBeCloseTo', (e) => e.toBeCloseTo(expected, digits));
  Future<S?> toMatchSchema<S>(Schema<S> schema) => _poll('toMatchSchema', (e) => e.toMatchSchema(schema));
  Future<void> toBeOK() => _poll('toBeOK', (e) => e.toBeOK());
}
