/// The adaptive replay cache: an `agent.act` step that passed records its
/// actions; the next run replays them with no model call while the screen
/// still matches, and hands the rest of the step to the agent when it no
/// longer does.
library;

import 'dart:convert';

import '../config.dart';
import '../engine/node.dart';
import '../errors.dart';
import '../secrets.dart';
import 'store.dart';

const cacheEntryVersion = 1;

/// What a recorded action targeted, by meaning rather than by id: ids do not
/// survive a relaunch.
final class TargetDescriptor {
  const TargetDescriptor({this.role, this.name, this.text, this.testId, this.placeholder, this.ordinal = 0});

  factory TargetDescriptor.of(SemanticNode node, SemanticNode root) {
    final probe = TargetDescriptor(
      role: node.role,
      name: node.name,
      text: node.text,
      testId: node.testId,
      placeholder: node.attributes['placeholder'],
    );
    final twins = probe.candidates(root);
    final ordinal = twins.indexOf(node);
    return TargetDescriptor(
      role: probe.role,
      name: probe.name,
      text: probe.text,
      testId: probe.testId,
      placeholder: probe.placeholder,
      ordinal: ordinal < 0 ? 0 : ordinal,
    );
  }

  factory TargetDescriptor.fromJson(Map<String, Object?> json) => TargetDescriptor(
    role: json['role'] as String?,
    name: json['name'] as String?,
    text: json['text'] as String?,
    testId: json['testId'] as String?,
    placeholder: json['placeholder'] as String?,
    ordinal: (json['ordinal'] as num?)?.toInt() ?? 0,
  );

  final String? role;
  final String? name;
  final String? text;
  final String? testId;
  final String? placeholder;
  final int ordinal;

  bool get usable => testId != null || name != null || text != null || placeholder != null;

  List<SemanticNode> candidates(SemanticNode root) => [
    for (final node in root.descendantsAndSelf)
      if (node.role == role &&
          (testId == null || node.testId == testId) &&
          (testId != null || (node.name == name && node.text == text && node.attributes['placeholder'] == placeholder)))
        node,
  ];

  /// The one node this descriptor names in [root], or null.
  SemanticNode? locate(SemanticNode root) {
    final found = candidates(root);
    if (found.isEmpty) return null;
    final visible = found.where((n) => n.visible).toList();
    final pool = visible.length == 1 ? visible : found;
    if (pool.length == 1) return pool.single;
    return ordinal < pool.length ? pool[ordinal] : null;
  }

  Map<String, Object?> toJson() => {
    'role': ?role,
    'name': ?name,
    'text': ?text,
    'testId': ?testId,
    'placeholder': ?placeholder,
    if (ordinal != 0) 'ordinal': ordinal,
  };

  @override
  String toString() => [
    role ?? 'node',
    if (name != null) jsonEncode(name),
    if (testId != null) 'testid=${jsonEncode(testId)}',
    if (name == null && text != null) 'text=${jsonEncode(text)}',
  ].join(' ');
}

/// One recorded grammar action.
final class RecordedAction {
  const RecordedAction({
    required this.name,
    this.target,
    this.value,
    this.secret,
    this.key,
    this.direction,
    this.checked,
    this.summary = '',
  });

  factory RecordedAction.fromJson(Map<String, Object?> json) => RecordedAction(
    name: json['name'] as String,
    target: json['target'] == null ? null : TargetDescriptor.fromJson((json['target'] as Map).cast()),
    value: json['value'] as String?,
    secret: json['secret'] as String?,
    key: json['key'] as String?,
    direction: json['direction'] as String?,
    checked: json['checked'] as bool?,
    summary: json['summary'] as String? ?? '',
  );

  /// `tap`, `doubleTap`, `longPress`, `type`, `typeFocused`, `typeSecret`,
  /// `press`, `scroll`, `scrollTo`, `scrollUntil`, `check`, `back`,
  /// `dismissKeyboard`.
  final String name;
  final TargetDescriptor? target;

  /// Typed text, with `{{param}}` slots for `unique()` values.
  final String? value;
  final String? secret;
  final String? key;
  final String? direction;
  final bool? checked;
  final String summary;

  Map<String, Object?> toJson() => {
    'name': name,
    if (target != null) 'target': target!.toJson(),
    'value': ?value,
    'secret': ?secret,
    'key': ?key,
    'direction': ?direction,
    'checked': ?checked,
    if (summary.isNotEmpty) 'summary': summary,
  };
}

/// One cache entry: a passed `act` step's actions and where it started and ended.
final class CachedStep {
  const CachedStep({
    required this.instruction,
    required this.actions,
    required this.summary,
    this.startLocation,
    this.endLocation,
    required this.recordedAt,
  });

  factory CachedStep.fromJson(Map<String, Object?> json) {
    if (json['version'] != cacheEntryVersion) throw const FormatException('cache entry version');
    return CachedStep(
      instruction: json['instruction'] as String,
      actions: [for (final a in (json['actions'] as List).cast<Map>()) RecordedAction.fromJson(a.cast())],
      summary: json['summary'] as String? ?? '',
      startLocation: json['startLocation'] as String?,
      endLocation: json['endLocation'] as String?,
      recordedAt: json['recordedAt'] as String? ?? '',
    );
  }

  final String instruction;
  final List<RecordedAction> actions;
  final String summary;
  final String? startLocation;
  final String? endLocation;
  final String recordedAt;

  Map<String, Object?> toJson() => {
    'version': cacheEntryVersion,
    'instruction': instruction,
    'startLocation': ?startLocation,
    'endLocation': ?endLocation,
    'summary': summary,
    'recordedAt': recordedAt,
    'actions': [for (final a in actions) a.toJson()],
  };
}

/// How the cache took part in one step, as `ActResult.cache` reports it.
final class StepCacheInfo {
  const StepCacheInfo({required this.key, required this.status, this.replayedActions = 0, this.reason});

  /// `hit` (replayed to the end), `partial` (handed to the agent), `miss`, `recorded`, `off`.
  final String status;
  final String key;
  final int replayedActions;
  final String? reason;

  @override
  String toString() => reason == null ? status : '$status ($reason)';
}

/// The cache of one attempt: lookups now, writes once the test passes.
final class CacheSession {
  CacheSession({required this.store, required this.mode, required this.strict, required this.identity});

  factory CacheSession.off() =>
      CacheSession(store: MemoryCacheStore(), mode: CacheMode.off, strict: false, identity: '');

  final CacheStore store;
  final CacheMode mode;
  final bool strict;

  /// The app identity and platform the keys join.
  final String identity;
  final Map<String, CachedStep> _staged = {};
  final Set<String> _stale = {};

  bool get enabled => mode != CacheMode.off;
  bool get writable => mode == CacheMode.readWrite && !strict;

  /// A locator or screen action ran in the test body; replays stay valid,
  /// since the body runs the same calls each run.
  void recordManual() {}

  /// The entry key for an instruction and its params, `unique()` values as slots.
  String keyFor(String instruction, Map<String, Object?>? params, String agentName) {
    final material = jsonEncode({
      'v': cacheEntryVersion,
      'identity': identity,
      'agent': agentName,
      'instruction': instruction,
      'params': params == null ? null : templateParams(params),
    });
    return digest(material);
  }

  Future<CachedStep?> lookup(String key) async {
    if (!enabled) return null;
    final raw = await store.read(key);
    if (raw == null) return null;
    try {
      return CachedStep.fromJson((jsonDecode(raw) as Map).cast());
    } on Object {
      if (strict) throw AgentError(AgentErrorCode.replayStale, 'the cache entry $key is unreadable');
      return null;
    }
  }

  void stage(String key, CachedStep entry) {
    if (writable) _staged[key] = entry;
  }

  void markStale(String key) {
    if (writable) _stale.add(key);
  }

  /// Writes what this attempt recorded; called when the test passed.
  Future<int> commit() async {
    if (!writable) return 0;
    for (final key in _stale) {
      if (!_staged.containsKey(key)) await store.delete(key);
    }
    for (final MapEntry(:key, :value) in _staged.entries) {
      await store.write(key, jsonEncode(value.toJson()));
    }
    final written = _staged.length;
    _staged.clear();
    _stale.clear();
    return written;
  }
}

/// Params as the cache keys them: `unique()` values become a slot, a secret its name.
Object? templateParams(Object? value) => switch (value) {
  Unique() => '<unique>',
  Secret(:final name) => '<secret:$name>',
  Map() => {for (final e in value.entries) '${e.key}': templateParams(e.value)},
  List() => value.map(templateParams).toList(),
  _ => value,
};

/// [text] with each `unique()` value in [params] replaced by its `{{name}}` slot.
String slotUniques(String text, Map<String, Object?>? params) {
  if (params == null) return text;
  var out = text;
  for (final MapEntry(:key, :value) in params.entries) {
    if (value is Unique && value.value.isNotEmpty) out = out.replaceAll(value.value, '{{$key}}');
  }
  return out;
}

/// [text] with `{{name}}` slots filled from this run's `unique()` values.
String fillSlots(String text, Map<String, Object?>? params) {
  if (params == null) return text;
  return text.replaceAllMapped(RegExp(r'\{\{([^}]+)\}\}'), (m) {
    final value = params[m.group(1)];
    return value is Unique ? value.value : m.group(0)!;
  });
}

/// A 128-bit FNV-1a digest of [text], hex.
String digest(String text) {
  final bytes = utf8.encode(text);
  String fnv(int seed) {
    // 64-bit FNV-1a, computed in two 32-bit halves so it is exact on every platform.
    var hi = 0xcbf29ce4 ^ seed, lo = 0x84222325;
    for (final b in bytes) {
      lo ^= b;
      // multiply by the FNV prime 0x100000001b3 = (1 << 40) + 0x1b3
      final loMul = lo * 0x1b3;
      final hiMul = hi * 0x1b3 + (lo << 8) + (loMul ~/ 0x100000000);
      lo = loMul & 0xffffffff;
      hi = hiMul & 0xffffffff;
    }
    return hi.toRadixString(16).padLeft(8, '0') + lo.toRadixString(16).padLeft(8, '0');
  }

  return fnv(0) + fnv(0x5bd1e995);
}
