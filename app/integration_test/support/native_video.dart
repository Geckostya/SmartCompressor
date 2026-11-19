import 'dart:io';

import 'package:flutter/services.dart';

Future<List<int>> readNativeVideo(String name) async {
  const media = MethodChannel('smartcompressor/media');
  final root = (await media.invokeMethod<String>('storageRoot'))!;
  final file = File('$root/test-video/$name');
  if (!await file.exists()) {
    throw StateError('Missing $name. Run app/tool/stage-android-video.py.');
  }
  return file.readAsBytes();
}
