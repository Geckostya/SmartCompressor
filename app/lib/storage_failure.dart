import 'dart:io';

String storageFailureCode(FileSystemException failure) {
  final code = failure.osError?.errorCode;
  final full = Platform.isWindows
      ? code == 39 || code == 112
      : code == 28 || code == 122;
  return full ? 'no_space' : 'storage_error';
}
