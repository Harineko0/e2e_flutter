/// Structural equality and the asymmetric matchers.
library;

/// A stand-in for a value inside `toEqual`, `toMatchObject`, `toContain`,
/// and `toHaveProperty`.
abstract class AsymmetricMatcher {
  const AsymmetricMatcher();
  bool asymmetricMatch(Object? other);
}

final class AnyOf<T> extends AsymmetricMatcher {
  @override
  bool asymmetricMatch(Object? other) => other is T;
  @override
  String toString() => 'Any<$T>';
}

final class Anything extends AsymmetricMatcher {
  const Anything();
  @override
  bool asymmetricMatch(Object? other) => other != null;
  @override
  String toString() => 'Anything';
}

final class ObjectContaining extends AsymmetricMatcher {
  const ObjectContaining(this.sample);
  final Map<Object?, Object?> sample;
  @override
  bool asymmetricMatch(Object? other) =>
      other is Map && sample.entries.every((e) => other.containsKey(e.key) && deepEquals(other[e.key], e.value));
  @override
  String toString() => 'ObjectContaining($sample)';
}

final class ArrayContaining extends AsymmetricMatcher {
  const ArrayContaining(this.sample);
  final List<Object?> sample;
  @override
  bool asymmetricMatch(Object? other) => other is Iterable && sample.every((s) => other.any((o) => deepEquals(o, s)));
  @override
  String toString() => 'ArrayContaining($sample)';
}

final class StringContaining extends AsymmetricMatcher {
  const StringContaining(this.sample);
  final String sample;
  @override
  bool asymmetricMatch(Object? other) => other is String && other.contains(sample);
  @override
  String toString() => 'StringContaining("$sample")';
}

final class StringMatching extends AsymmetricMatcher {
  const StringMatching(this.pattern);
  final RegExp pattern;
  @override
  bool asymmetricMatch(Object? other) => other is String && pattern.hasMatch(other);
  @override
  String toString() => 'StringMatching(/${pattern.pattern}/)';
}

/// Recursive structural equality: maps by keys, lists in order, sets as sets,
/// numbers by value, asymmetric matchers by their own rule.
bool deepEquals(Object? a, Object? b) {
  if (b is AsymmetricMatcher) return b.asymmetricMatch(a);
  if (a is AsymmetricMatcher) return a.asymmetricMatch(b);
  if (identical(a, b)) return true;
  if (a is num && b is num) return a == b;
  if (a is Map && b is Map) {
    final aKeys = a.keys.where((k) => a[k] != null).toSet();
    final bKeys = b.keys.where((k) => b[k] != null).toSet();
    if (aKeys.length != bKeys.length || !aKeys.every(bKeys.contains)) return false;
    return aKeys.every((k) => deepEquals(a[k], b[k]));
  }
  if (a is Set && b is Set) return a.length == b.length && a.every((x) => b.any((y) => deepEquals(x, y)));
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Whether [actual] holds every property of [expected], recursively.
bool matchesObject(Object? actual, Object? expected) {
  if (expected is AsymmetricMatcher) return expected.asymmetricMatch(actual);
  if (expected is Map) {
    if (actual is! Map) return false;
    return expected.entries.every((e) => actual.containsKey(e.key) && matchesObject(actual[e.key], e.value));
  }
  if (expected is List) {
    if (actual is! List || actual.length != expected.length) return false;
    for (var i = 0; i < expected.length; i++) {
      if (!matchesObject(actual[i], expected[i])) return false;
    }
    return true;
  }
  return deepEquals(actual, expected);
}

/// JavaScript-style truthiness for Dart values.
bool truthy(Object? value) => switch (value) {
  null => false,
  bool() => value,
  num() => value != 0 && !value.isNaN,
  String() => value.isNotEmpty,
  _ => true,
};

/// The value at [keys] inside maps and lists.
(bool, Object?) propertyAt(Object? root, List<Object> keys) {
  Object? current = root;
  for (final key in keys) {
    if (current is Map && current.containsKey(key)) {
      current = current[key];
    } else if (current is List) {
      final index = key is int ? key : int.tryParse('$key');
      if (index == null || index < 0 || index >= current.length) return (false, null);
      current = current[index];
    } else {
      return (false, null);
    }
  }
  return (true, current);
}
