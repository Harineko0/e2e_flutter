/// The `request` fixture: HTTP calls from a test, each one a step.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'errors.dart';
import 'runner/attempt.dart';

/// An HTTP response with its whole body read.
final class WebResponse {
  WebResponse._(this.url, this.status, this.headers, this._body);

  final String url;
  final int status;

  /// Lower-cased names.
  final Map<String, String> headers;
  final Uint8List _body;

  bool get ok => status >= 200 && status < 300;
  Future<Uint8List> body() async => _body;
  Future<String> text() async => utf8.decode(_body, allowMalformed: true);
  Future<T> json<T>() async {
    try {
      return jsonDecode(await text()) as T;
    } on FormatException catch (error) {
      throw AgentError(AgentErrorCode.actionFailed, 'the body of $url is not JSON: ${error.message}');
    }
  }

  @override
  String toString() => 'WebResponse($status $url)';
}

/// HTTP calls from a test. An absolute URL goes where it names; a path
/// resolves against [baseUrl] when one is set.
final class APIRequest {
  APIRequest({this.baseUrl, http.Client? client}) : _client = client;

  final Uri? baseUrl;
  final http.Client? _client;

  Future<WebResponse> get(String url, {Map<String, String>? headers, Duration? timeout}) =>
      fetch(url, method: 'GET', headers: headers, timeout: timeout);
  Future<WebResponse> post(String url, {Map<String, String>? headers, Object? json, String? body, Duration? timeout}) =>
      fetch(url, method: 'POST', headers: headers, json: json, body: body, timeout: timeout);
  Future<WebResponse> put(String url, {Map<String, String>? headers, Object? json, String? body, Duration? timeout}) =>
      fetch(url, method: 'PUT', headers: headers, json: json, body: body, timeout: timeout);
  Future<WebResponse> patch(
    String url, {
    Map<String, String>? headers,
    Object? json,
    String? body,
    Duration? timeout,
  }) => fetch(url, method: 'PATCH', headers: headers, json: json, body: body, timeout: timeout);
  Future<WebResponse> delete(
    String url, {
    Map<String, String>? headers,
    Object? json,
    String? body,
    Duration? timeout,
  }) => fetch(url, method: 'DELETE', headers: headers, json: json, body: body, timeout: timeout);
  Future<WebResponse> head(String url, {Map<String, String>? headers, Duration? timeout}) =>
      fetch(url, method: 'HEAD', headers: headers, timeout: timeout);

  Future<WebResponse> fetch(
    String url, {
    String method = 'GET',
    Map<String, String>? headers,
    Object? json,
    String? body,
    Duration? timeout,
  }) {
    if (json != null && body != null)
      throw TestError(TestErrorCode.invalidArgument, 'request takes json or body, not both');
    final uri = _resolve(url);
    final attempt = Attempt.current;
    Future<WebResponse> send() async {
      final request = http.Request(method, uri);
      if (headers != null) request.headers.addAll(headers);
      if (json != null) {
        request.headers.putIfAbsent('content-type', () => 'application/json');
        request.body = jsonEncode(json);
      } else if (body != null) {
        request.body = body;
      }
      final client = _client ?? http.Client();
      try {
        final limit = timeout ?? attempt?.config.actionTimeout ?? const Duration(seconds: 30);
        final streamed = await client.send(request).timeout(limit);
        final bytes = await streamed.stream.toBytes().timeout(limit);
        return WebResponse._(uri.toString(), streamed.statusCode, {
          for (final e in streamed.headers.entries) e.key.toLowerCase(): e.value,
        }, bytes);
      } on Exception catch (error) {
        throw AgentError(AgentErrorCode.actionFailed, '$method $uri failed: $error');
      } finally {
        if (_client == null) client.close();
      }
    }

    if (attempt == null) return send();
    return attempt.step('request.${method.toLowerCase()}', '$method ${uri.replace(query: '')}', (record) async {
      final response = await attempt.engine.runAsync(send);
      record.data['status'] = response.status;
      return response;
    });
  }

  Uri _resolve(String url) {
    final parsed = Uri.parse(url);
    if (parsed.hasScheme) return parsed;
    final base = baseUrl;
    if (base == null)
      throw TestError(TestErrorCode.invalidArgument, 'request needs an absolute URL: the target declares no base URL');
    return base.resolveUri(parsed);
  }
}
