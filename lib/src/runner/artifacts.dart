/// Screenshots and other evidence an attempt writes.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../engine/flutter_engine.dart';
import '../engine/node.dart';

/// The results directory of a run: `.e2e/results` on a host, the app's
/// temporary directory on a device.
Directory resultsRoot() {
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    return Directory('${Directory.systemTemp.path}/e2e/results');
  }
  return Directory('.e2e/results');
}

final class Artifacts {
  Artifacts(this.engine, List<String> titlePath, int retry)
    : directory = Directory('${resultsRoot().path}/${_slug(titlePath.join('-'))}${retry == 0 ? '' : '-retry$retry'}');

  final FlutterEngine engine;
  final Directory directory;
  int _count = 0;

  /// Paths written, in order.
  final List<String> written = [];

  static String _slug(String text) {
    final slug = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return slug.isEmpty ? 'test' : (slug.length > 80 ? slug.substring(0, 80) : slug);
  }

  Future<String> saveScreenshot(String label, Pixels pixels, {ui.Rect? crop}) async {
    final bytes = crop == null ? pixels.png : await _crop(pixels, crop);
    _count += 1;
    final file = File('${directory.path}/${_count.toString().padLeft(3, '0')}-${_slug(label)}.png');
    await engine.runAsync(() async {
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
    });
    written.add(file.absolute.path);
    return file.absolute.path;
  }

  Future<Uint8List> _crop(Pixels pixels, ui.Rect crop) => engine.runAsync(() async {
    final codec = await ui.instantiateImageCodec(pixels.png);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final scale = pixels.scale;
    final source = ui.Rect.fromLTRB(
      crop.left * scale,
      crop.top * scale,
      crop.right * scale,
      crop.bottom * scale,
    ).intersect(ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()));
    if (source.isEmpty) return pixels.png;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(image, source, ui.Rect.fromLTWH(0, 0, source.width, source.height), ui.Paint());
    final picture = recorder.endRecording();
    final cropped = await picture.toImage(source.width.round(), source.height.round());
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    cropped.dispose();
    return data!.buffer.asUint8List();
  });
}
