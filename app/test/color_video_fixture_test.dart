import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/color_video_fixture.dart';

int boxType(Uint8List bytes, String type) {
  final signature = ascii.encode(type);
  for (var i = 4; i <= bytes.length - signature.length; i++) {
    if (List.generate(
      signature.length,
      (j) => bytes[i + j],
    ).asMap().entries.every((e) => e.value == signature[e.key])) {
      return i;
    }
  }
  throw StateError('Missing $type box');
}

void main() {
  for (final fixture in [
    ('consistent', consistentVideoBase64, [2, 2, 1]),
    ('matrix conflict', conflictingVideoBase64, [1, 1, 1]),
    ('range conflict', conflictingRangeVideoBase64, [1, 1, 1]),
  ]) {
    test('${fixture.$1} has portable AVC timing and deliberate nclx tags', () {
      final bytes = base64Decode(fixture.$2);
      final data = ByteData.sublistView(bytes);
      final avcc = boxType(bytes, 'avcC');
      expect(bytes[avcc + 5], 66, reason: 'Baseline AVC, not High profile');
      final samples = boxType(bytes, 'stsz');
      expect(data.getUint32(samples + 12), 30);
      final mediaHeader = boxType(bytes, 'mdhd');
      final timescale = data.getUint32(mediaHeader + 16);
      final duration = data.getUint32(mediaHeader + 20);
      expect(duration / timescale, 1);
      expect(
        ascii.decode(bytes, allowInvalid: true),
        isNot(contains('ctts')),
        reason: 'No B-frame composition offset',
      );
      final color = boxType(bytes, 'colr');
      expect(ascii.decode(bytes.sublist(color + 4, color + 8)), 'nclx');
      expect(
        List.generate(3, (i) => data.getUint16(color + 8 + i * 2)),
        fixture.$3,
      );
      expect(bytes[color + 14] & 128, 0, reason: 'MP4 range stays limited');
    });
  }
}
