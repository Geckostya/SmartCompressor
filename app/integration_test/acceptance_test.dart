import 'package:flutter_test/flutter_test.dart';

import 'startup_test.dart' as startup;
import 'jpeg_stream_test.dart' as jpeg_stream;
import 'destination_test.dart' as destination;
import 'settings_test.dart' as settings;
import 'block_one_test.dart' as block_one;
import 'block_two_test.dart' as block_two;
import 'block_three_test.dart' as block_three;
import 'video_color_test.dart' as video_color;
import 'video_input_test.dart' as video_input;

// One native regression; grouping isolates fixture hooks.
// Cold restart preparation is opt-in: --dart-define=SC_COLD_PREPARE=true.
void main() {
  group('startup', startup.main);
  group('jpeg_stream', jpeg_stream.main);
  group('destination', destination.main);
  group('settings', settings.main);
  // block_one registers the native thumbnail suite for standalone use too.
  // Register it only through that group to avoid running every fixture twice.
  group('block_one', block_one.main);
  group('block_two', block_two.main);
  group('block_three', block_three.main);
  group('video_color', video_color.main);
  group('video_input', video_input.main);
}
