import 'package:flutter_test/flutter_test.dart';

import 'color_vui_regression_test.dart' as color;
import 'comparison_android_test.dart' as comparison;
import 'video_compatibility_queue_test.dart' as compatibility;

void main() {
  group('native comparison', comparison.main);
  group('video compatibility queue', compatibility.main);
  group('native color and container cases', color.main);
}
