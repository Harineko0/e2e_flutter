/// A small schema validator in the spirit of Standard Schema / Zod: it
/// validates a JSON value and describes itself as JSON Schema for the model.
/// `agent.extract`, `expect(value).toMatchSchema`, and `defineTool` take it.
///
/// ```dart
/// final todos = z.object({'titles': z.array(z.string())});
/// final data = await agent.extract('every todo title', schema: todos);
/// ```
library;

/// One problem a validation found, with the path to the value.
final class SchemaIssue {
  const SchemaIssue(this.message, [this.path = const []]);
  final String message;
  final List<Object> path;

  @override
  String toString() => path.isEmpty ? message : '${path.join('.')}: $message';
}

/// The outcome of [Schema.validate].
sealed class SchemaResult<T> {
  const SchemaResult();
}

final class SchemaSuccess<T> extends SchemaResult<T> {
  const SchemaSuccess(this.value);
  final T value;
}

final class SchemaFailure<T> extends SchemaResult<T> {
  const SchemaFailure(this.issues);
  final List<SchemaIssue> issues;
}

/// Thrown by [Schema.parse] on invalid input.
final class SchemaError implements Exception {
  SchemaError(this.issues);
  final List<SchemaIssue> issues;
  @override
  String toString() => 'SchemaError: ${issues.join('; ')}';
}

/// A validator of JSON values whose output is [T].
abstract class Schema<T> {
  const Schema({this.description});

  final String? description;

  /// The JSON Schema the model is shown.
  Map<String, Object?> toJsonSchema();

  /// Validates [value] at [path].
  SchemaResult<T> validateAt(Object? value, List<Object> path);

  SchemaResult<T> validate(Object? value) => validateAt(value, const []);

  /// The validated value, or a [SchemaError].
  T parse(Object? value) => switch (validate(value)) {
    SchemaSuccess(:final value) => value,
    SchemaFailure(:final issues) => throw SchemaError(issues),
  };

  /// Whether an object field of this schema may be absent.
  bool get isOptional => false;

  Map<String, Object?> _withDescription(Map<String, Object?> schema) =>
      description == null ? schema : {...schema, 'description': description};

  Schema<T?> optional() => _Optional<T>(this);
  Schema<T?> nullable() => _Nullable<T>(this);
  Schema<R> transform<R>(R Function(T value) convert) => _Transform<T, R>(this, convert);
  Schema<T> describe(String description) => _Described<T>(this, description);
  Schema<T> refine(bool Function(T value) check, String message) => _Refined<T>(this, check, message);
}

final class _Optional<T> extends Schema<T?> {
  const _Optional(this.inner);
  final Schema<T> inner;
  @override
  bool get isOptional => true;
  @override
  Map<String, Object?> toJsonSchema() => inner.toJsonSchema();
  @override
  SchemaResult<T?> validateAt(Object? value, List<Object> path) {
    if (value == null) return const SchemaSuccess(null);
    return switch (inner.validateAt(value, path)) {
      SchemaSuccess(:final value) => SchemaSuccess(value),
      SchemaFailure(:final issues) => SchemaFailure(issues),
    };
  }
}

final class _Nullable<T> extends Schema<T?> {
  const _Nullable(this.inner);
  final Schema<T> inner;
  @override
  bool get isOptional => inner.isOptional;
  @override
  Map<String, Object?> toJsonSchema() => {
    'anyOf': [
      inner.toJsonSchema(),
      {'type': 'null'},
    ],
  };
  @override
  SchemaResult<T?> validateAt(Object? value, List<Object> path) {
    if (value == null) return const SchemaSuccess(null);
    return switch (inner.validateAt(value, path)) {
      SchemaSuccess(:final value) => SchemaSuccess(value),
      SchemaFailure(:final issues) => SchemaFailure(issues),
    };
  }
}

final class _Transform<T, R> extends Schema<R> {
  const _Transform(this.inner, this.convert);
  final Schema<T> inner;
  final R Function(T value) convert;
  @override
  bool get isOptional => inner.isOptional;
  @override
  Map<String, Object?> toJsonSchema() => inner.toJsonSchema();
  @override
  SchemaResult<R> validateAt(Object? value, List<Object> path) => switch (inner.validateAt(value, path)) {
    SchemaSuccess(:final value) => SchemaSuccess(convert(value)),
    SchemaFailure(:final issues) => SchemaFailure(issues),
  };
}

final class _Described<T> extends Schema<T> {
  const _Described(this.inner, String description) : super(description: description);
  final Schema<T> inner;
  @override
  bool get isOptional => inner.isOptional;
  @override
  Map<String, Object?> toJsonSchema() => {...inner.toJsonSchema(), 'description': description};
  @override
  SchemaResult<T> validateAt(Object? value, List<Object> path) => inner.validateAt(value, path);
}

final class _Refined<T> extends Schema<T> {
  const _Refined(this.inner, this.check, this.message);
  final Schema<T> inner;
  final bool Function(T value) check;
  final String message;
  @override
  bool get isOptional => inner.isOptional;
  @override
  Map<String, Object?> toJsonSchema() => inner.toJsonSchema();
  @override
  SchemaResult<T> validateAt(Object? value, List<Object> path) {
    final result = inner.validateAt(value, path);
    if (result case SchemaSuccess(:final value) when !check(value)) {
      return SchemaFailure([SchemaIssue(message, path)]);
    }
    return result;
  }
}

String _typeName(Object? value) => switch (value) {
  null => 'null',
  String() => 'string',
  int() => 'integer',
  num() => 'number',
  bool() => 'boolean',
  List() => 'array',
  Map() => 'object',
  _ => value.runtimeType.toString(),
};

final class StringSchema extends Schema<String> {
  const StringSchema({this.minLength, this.maxLength, this.pattern, super.description});
  final int? minLength;
  final int? maxLength;
  final RegExp? pattern;

  StringSchema min(int length) =>
      StringSchema(minLength: length, maxLength: maxLength, pattern: pattern, description: description);
  StringSchema max(int length) =>
      StringSchema(minLength: minLength, maxLength: length, pattern: pattern, description: description);
  StringSchema regex(RegExp re) =>
      StringSchema(minLength: minLength, maxLength: maxLength, pattern: re, description: description);

  @override
  Map<String, Object?> toJsonSchema() => _withDescription({
    'type': 'string',
    if (minLength != null) 'minLength': minLength,
    if (maxLength != null) 'maxLength': maxLength,
    if (pattern != null) 'pattern': pattern!.pattern,
  });

  @override
  SchemaResult<String> validateAt(Object? value, List<Object> path) {
    if (value is! String) return SchemaFailure([SchemaIssue('expected string, received ${_typeName(value)}', path)]);
    if (minLength != null && value.length < minLength!) {
      return SchemaFailure([SchemaIssue('expected at least $minLength characters', path)]);
    }
    if (maxLength != null && value.length > maxLength!) {
      return SchemaFailure([SchemaIssue('expected at most $maxLength characters', path)]);
    }
    if (pattern != null && !pattern!.hasMatch(value)) {
      return SchemaFailure([SchemaIssue('expected to match ${pattern!.pattern}', path)]);
    }
    return SchemaSuccess(value);
  }
}

final class NumberSchema<N extends num> extends Schema<N> {
  const NumberSchema({this.integer = false, this.minimum, this.maximum, super.description});
  final bool integer;
  final num? minimum;
  final num? maximum;

  NumberSchema<N> min(num value) =>
      NumberSchema<N>(integer: integer, minimum: value, maximum: maximum, description: description);
  NumberSchema<N> max(num value) =>
      NumberSchema<N>(integer: integer, minimum: minimum, maximum: value, description: description);

  @override
  Map<String, Object?> toJsonSchema() => _withDescription({
    'type': integer ? 'integer' : 'number',
    if (minimum != null) 'minimum': minimum,
    if (maximum != null) 'maximum': maximum,
  });

  @override
  SchemaResult<N> validateAt(Object? value, List<Object> path) {
    if (value is! num) return SchemaFailure([SchemaIssue('expected number, received ${_typeName(value)}', path)]);
    if (integer && value != value.roundToDouble()) {
      return SchemaFailure([SchemaIssue('expected integer', path)]);
    }
    if (minimum != null && value < minimum!) return SchemaFailure([SchemaIssue('expected >= $minimum', path)]);
    if (maximum != null && value > maximum!) return SchemaFailure([SchemaIssue('expected <= $maximum', path)]);
    final out = integer ? value.toInt() : value.toDouble();
    return SchemaSuccess(out as N);
  }
}

final class BooleanSchema extends Schema<bool> {
  const BooleanSchema({super.description});
  @override
  Map<String, Object?> toJsonSchema() => _withDescription({'type': 'boolean'});
  @override
  SchemaResult<bool> validateAt(Object? value, List<Object> path) => value is bool
      ? SchemaSuccess(value)
      : SchemaFailure([SchemaIssue('expected boolean, received ${_typeName(value)}', path)]);
}

final class EnumSchema extends Schema<String> {
  const EnumSchema(this.values, {super.description});
  final List<String> values;
  @override
  Map<String, Object?> toJsonSchema() => _withDescription({'type': 'string', 'enum': values});
  @override
  SchemaResult<String> validateAt(Object? value, List<Object> path) => value is String && values.contains(value)
      ? SchemaSuccess(value)
      : SchemaFailure([SchemaIssue('expected one of ${values.map((v) => '"$v"').join(', ')}', path)]);
}

final class LiteralSchema<T> extends Schema<T> {
  const LiteralSchema(this.value, {super.description});
  final T value;
  @override
  Map<String, Object?> toJsonSchema() => _withDescription({'const': value});
  @override
  SchemaResult<T> validateAt(Object? input, List<Object> path) =>
      input == value ? SchemaSuccess(value) : SchemaFailure([SchemaIssue('expected ${_quote(value)}', path)]);
  static String _quote(Object? v) => v is String ? '"$v"' : '$v';
}

final class ArraySchema<T> extends Schema<List<T>> {
  const ArraySchema(this.item, {this.minItems, this.maxItems, super.description});
  final Schema<T> item;
  final int? minItems;
  final int? maxItems;

  ArraySchema<T> min(int n) => ArraySchema<T>(item, minItems: n, maxItems: maxItems, description: description);
  ArraySchema<T> max(int n) => ArraySchema<T>(item, minItems: minItems, maxItems: n, description: description);

  @override
  Map<String, Object?> toJsonSchema() => _withDescription({
    'type': 'array',
    'items': item.toJsonSchema(),
    if (minItems != null) 'minItems': minItems,
    if (maxItems != null) 'maxItems': maxItems,
  });

  @override
  SchemaResult<List<T>> validateAt(Object? value, List<Object> path) {
    if (value is! List) return SchemaFailure([SchemaIssue('expected array, received ${_typeName(value)}', path)]);
    final issues = <SchemaIssue>[];
    if (minItems != null && value.length < minItems!) {
      issues.add(SchemaIssue('expected at least $minItems items', path));
    }
    if (maxItems != null && value.length > maxItems!) issues.add(SchemaIssue('expected at most $maxItems items', path));
    final out = <T>[];
    for (var i = 0; i < value.length; i++) {
      switch (item.validateAt(value[i], [...path, i])) {
        case SchemaSuccess(:final value):
          out.add(value);
        case SchemaFailure(issues: final found):
          issues.addAll(found);
      }
    }
    return issues.isEmpty ? SchemaSuccess(out) : SchemaFailure(issues);
  }
}

final class ObjectSchema extends Schema<Map<String, Object?>> {
  const ObjectSchema(this.shape, {this.strict = false, super.description});
  final Map<String, Schema<Object?>> shape;

  /// Rejects keys the shape does not declare.
  final bool strict;

  ObjectSchema strictKeys() => ObjectSchema(shape, strict: true, description: description);

  @override
  Map<String, Object?> toJsonSchema() => _withDescription({
    'type': 'object',
    'properties': {for (final e in shape.entries) e.key: e.value.toJsonSchema()},
    'required': [
      for (final e in shape.entries)
        if (!e.value.isOptional) e.key,
    ],
    'additionalProperties': false,
  });

  @override
  SchemaResult<Map<String, Object?>> validateAt(Object? value, List<Object> path) {
    if (value is! Map) return SchemaFailure([SchemaIssue('expected object, received ${_typeName(value)}', path)]);
    final issues = <SchemaIssue>[];
    final out = <String, Object?>{};
    for (final MapEntry(:key, value: schema) in shape.entries) {
      final present = value.containsKey(key);
      if (!present && schema.isOptional) continue;
      if (!present) {
        issues.add(SchemaIssue('required', [...path, key]));
        continue;
      }
      switch (schema.validateAt(value[key], [...path, key])) {
        case SchemaSuccess(value: final v):
          out[key] = v;
        case SchemaFailure(issues: final found):
          issues.addAll(found);
      }
    }
    if (strict) {
      for (final key in value.keys) {
        if (!shape.containsKey(key)) issues.add(SchemaIssue('unrecognized key "$key"', path));
      }
    }
    return issues.isEmpty ? SchemaSuccess(out) : SchemaFailure(issues);
  }
}

final class AnySchema extends Schema<Object?> {
  const AnySchema({super.description});
  @override
  Map<String, Object?> toJsonSchema() => _withDescription({});
  @override
  SchemaResult<Object?> validateAt(Object? value, List<Object> path) => SchemaSuccess(value);
}

final class UnionSchema extends Schema<Object?> {
  const UnionSchema(this.options, {super.description});
  final List<Schema<Object?>> options;
  @override
  Map<String, Object?> toJsonSchema() => _withDescription({
    'anyOf': [for (final o in options) o.toJsonSchema()],
  });
  @override
  SchemaResult<Object?> validateAt(Object? value, List<Object> path) {
    final issues = <SchemaIssue>[];
    for (final option in options) {
      final result = option.validateAt(value, path);
      if (result is SchemaSuccess<Object?>) return result;
      issues.addAll((result as SchemaFailure<Object?>).issues);
    }
    return SchemaFailure([SchemaIssue('no union member matched: ${issues.join('; ')}', path)]);
  }
}

/// A schema from your own JSON Schema and validator.
final class CustomSchema<T> extends Schema<T> {
  const CustomSchema(this.jsonSchema, this.validator, {super.description});
  final Map<String, Object?> jsonSchema;
  final SchemaResult<T> Function(Object? value) validator;
  @override
  Map<String, Object?> toJsonSchema() => _withDescription(jsonSchema);
  @override
  SchemaResult<T> validateAt(Object? value, List<Object> path) => validator(value);
}

/// Schema builders, named after Zod.
// ignore: camel_case_types
abstract final class z {
  static StringSchema string() => const StringSchema();
  static NumberSchema<double> number() => const NumberSchema<double>();
  static NumberSchema<int> integer() => const NumberSchema<int>(integer: true);
  static BooleanSchema boolean() => const BooleanSchema();
  static EnumSchema enumOf(List<String> values) => EnumSchema(values);
  static LiteralSchema<T> literal<T>(T value) => LiteralSchema<T>(value);
  static ArraySchema<T> array<T>(Schema<T> item) => ArraySchema<T>(item);
  static ObjectSchema object(Map<String, Schema<Object?>> shape) => ObjectSchema(shape);
  static AnySchema any() => const AnySchema();
  static UnionSchema union(List<Schema<Object?>> options) => UnionSchema(options);
}
