import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'model.dart';

/// Shared transport for the HTTP providers: one POST, a JSON body back,
/// provider failures as [ModelException].
abstract class HttpLanguageModel extends LanguageModel {
  HttpLanguageModel({http.Client? client, this.headers = const {}, this.stallTimeout = const Duration(seconds: 20)})
    : _ownsClient = client == null,
      _client = client ?? _newClient();

  /// One client for every call, so the connection (and its TLS session) is
  /// kept alive between the turns of a step rather than set up each time.
  http.Client _client;
  final bool _ownsClient;

  /// A connection idle for longer than a few seconds is closed rather than
  /// reused: an emulator's NAT drops idle connections without a reset, and a
  /// request sent on one hangs until it is cut off.
  static http.Client _newClient() => IOClient(
    HttpClient()
      ..idleTimeout = const Duration(seconds: 4)
      ..connectionTimeout = const Duration(seconds: 10),
  );
  final Map<String, String> headers;

  /// How long one request may go without an answer before it is cut off
  /// and sent once more on a new connection. An emulator's network can
  /// leave a request hanging with no error; the step deadline still bounds
  /// the whole call.
  final Duration stallTimeout;

  Future<Map<String, Object?>> postJson(Uri url, Map<String, Object?> body, Map<String, String> requestHeaders) async {
    final payload = jsonEncode(body);
    for (var attempt = 0; ; attempt++) {
      try {
        return await _post(url, payload, requestHeaders);
      } on http.RequestAbortedException {
        if (attempt > 0) {
          throw ModelException('$provider/$modelId: no answer within ${stallTimeout.inSeconds}s, twice');
        }
        // Send again on new connections, never on one pooled with the stalled one.
        if (_ownsClient) {
          _client.close();
          _client = _newClient();
        }
      }
    }
  }

  Future<Map<String, Object?>> _post(Uri url, String payload, Map<String, String> requestHeaders) async {
    final stalled = Completer<void>();
    final timer = Timer(stallTimeout, stalled.complete);
    final request = http.AbortableRequest('POST', url, abortTrigger: stalled.future)
      ..headers.addAll({'content-type': 'application/json', ...headers, ...requestHeaders})
      ..body = payload;
    try {
      final response = await http.Response.fromStream(await _client.send(request));
      final text = utf8.decode(response.bodyBytes);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final lower = text.toLowerCase();
        throw ModelException(
          '$provider/$modelId: HTTP ${response.statusCode}: ${text.length > 600 ? '${text.substring(0, 600)}…' : text}',
          status: response.statusCode,
          overflow:
              lower.contains('context length') ||
              lower.contains('context_length') ||
              lower.contains('too many tokens') ||
              lower.contains('prompt is too long'),
        );
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, Object?>) {
        throw ModelException('$provider/$modelId: response is not a JSON object');
      }
      return decoded;
    } on ModelException {
      rethrow;
    } on http.RequestAbortedException {
      rethrow;
    } on Object catch (error) {
      throw ModelException('$provider/$modelId: $error');
    } finally {
      timer.cancel();
    }
  }
}

Map<String, Object?> mergeOptions(Map<String, Object?> body, Map<String, Object?>? options) =>
    options == null ? body : {...body, ...options};

Map<String, Object?> decodeArguments(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) return raw.cast<String, Object?>();
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on FormatException {
      return {'__unparsed': raw};
    }
  }
  return {};
}

String jsonEncodeSafe(Object? value) => jsonEncode(value, toEncodable: (v) => v.toString());
