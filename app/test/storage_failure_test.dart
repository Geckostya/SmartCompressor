import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/storage_failure.dart';

void main() {
  test('native disk exhaustion is distinguished from unavailable storage', () {
    final codes = Platform.isWindows ? [39, 112] : [28, 122];
    for (final code in codes) {
      expect(
        storageFailureCode(
          FileSystemException('write', 'scratch', OSError('full', code)),
        ),
        'no_space',
      );
    }
    expect(
      storageFailureCode(
        const FileSystemException('open', 'scratch', OSError('unavailable', 5)),
      ),
      'storage_error',
    );
  });
}
