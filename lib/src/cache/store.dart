/// Where replay-cache entries live.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The store abstraction: read and write entries by key digest. Implement
/// it to keep entries anywhere (an API, a shared drive).
abstract interface class CacheStore {
  Future<String?> read(String key);
  Future<void> write(String key, String entry);
  Future<void> delete(String key);
}

/// Entries in memory, for one run.
final class MemoryCacheStore implements CacheStore {
  MemoryCacheStore([Map<String, String>? entries]) : entries = entries ?? {};
  final Map<String, String> entries;
  @override
  Future<String?> read(String key) async => entries[key];
  @override
  Future<void> write(String key, String entry) async => entries[key] = entry;
  @override
  Future<void> delete(String key) async => entries.remove(key);
}

/// Every entry in one JSON file, `.e2e/cache/entries.json`: the same file a
/// device run reads as an asset, so one committed file serves both.
final class FileCacheStore implements CacheStore {
  FileCacheStore(this.file);
  final File file;

  Map<String, String> _load() {
    if (!file.existsSync()) return {};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      return decoded is Map ? decoded.map((k, v) => MapEntry(k as String, v is String ? v : jsonEncode(v))) : {};
    } on FormatException {
      return {};
    }
  }

  void _save(Map<String, String> entries) {
    file.parent.createSync(recursive: true);
    final temp = File('${file.path}.tmp');
    final sorted = Map.fromEntries(
      (entries.entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map((e) => MapEntry(e.key, _decoded(e.value))),
    );
    temp.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(sorted)}\n', flush: true);
    temp.renameSync(file.path);
  }

  @override
  Future<String?> read(String key) async => _load()[key];

  @override
  Future<void> write(String key, String entry) async => _save(_load()..[key] = entry);

  @override
  Future<void> delete(String key) async => _save(_load()..remove(key));
}

/// The default store on a device: entries are read from the asset
/// [assetKey] (the committed `.e2e/cache/entries.json`, listed under the
/// app's `flutter: assets:`), and new entries are sent back to the host at
/// the end of the run through `IntegrationTestWidgetsFlutterBinding.reportData`,
/// where `e2eDriver()` writes them into that file.
final class BundledCacheStore implements CacheStore {
  BundledCacheStore({this.assetKey = defaultCacheAsset, AssetBundle? bundle}) : _bundle = bundle;

  static const defaultCacheAsset = '.e2e/cache/entries.json';

  final String assetKey;
  final AssetBundle? _bundle;
  Map<String, String>? _entries;

  /// Entries written or deleted during this run: `null` marks a deletion.
  final Map<String, String?> changes = {};

  Future<Map<String, String>> _load() async {
    if (_entries != null) return _entries!;
    try {
      final text = await (_bundle ?? rootBundle).loadString(assetKey, cache: false);
      final decoded = jsonDecode(text);
      _entries = decoded is Map ? decoded.map((k, v) => MapEntry(k as String, v is String ? v : jsonEncode(v))) : {};
    } catch (_) {
      _entries = {};
    }
    return _entries!;
  }

  @override
  Future<String?> read(String key) async => (await _load())[key];

  @override
  Future<void> write(String key, String entry) async {
    (await _load())[key] = entry;
    changes[key] = entry;
  }

  @override
  Future<void> delete(String key) async {
    (await _load()).remove(key);
    changes[key] = null;
  }
}

/// The store a config without `cache.store` uses: the bundled store on a
/// device, files under `.e2e/cache/` in a host `flutter test` run.
CacheStore defaultCacheStore() {
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) return BundledCacheStore();
  return FileCacheStore(File('.e2e/cache/entries.json'));
}

/// An entry as the committed file shows it: the JSON object, not a string of it.
Object? _decoded(String entry) {
  try {
    return jsonDecode(entry);
  } on FormatException {
    return entry;
  }
}
