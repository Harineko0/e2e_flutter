import 'dart:convert';
import 'dart:io';

import 'package:e2e_flutter/e2e_flutter.dart' show GoogleModel, ModelMessage, ModelRequest;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  var requests = 0;

  setUp(() async {
    requests = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests += 1;
      await request.drain<void>();
      // The first request hangs, as a stalled connection on an emulator does.
      if (requests == 1) return;
      request.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'OK'},
                  ],
                },
                'finishReason': 'STOP',
              },
            ],
          }),
        );
      await request.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  test('a stalled request is cut off and sent again', () async {
    final model = GoogleModel(
      'gemini-test',
      apiKey: 'test',
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}/v1'),
      stallTimeout: const Duration(milliseconds: 300),
    );
    final watch = Stopwatch()..start();
    final response = await model.generate(ModelRequest(system: 's', messages: [ModelMessage.user('hi')]));
    expect(response.text, 'OK');
    expect(requests, 2);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });
}
