import 'dart:io';
import 'dart:typed_data';

/// Pauses one real file at a controlled I/O boundary in a regression test.
final class PausedFileOverride extends IOOverrides {
  PausedFileOverride(this.path, {this.beforeRead, this.beforeWrite});

  final String path;
  final Future<void> Function()? beforeRead;
  final Future<void> Function(List<int>)? beforeWrite;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == this.path ? _PausedFile(file, this) : file;
  }
}

class _PausedFile implements File {
  _PausedFile(this.file, this.pause);

  final File file;
  final PausedFileOverride pause;

  @override
  String get path => file.path;
  @override
  Directory get parent => file.parent;
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<int> length() => file.length();
  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      file.openRead(start, end);
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final handle = await file.open(mode: mode);
    return _PausedHandle(handle, mode, pause);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PausedHandle implements RandomAccessFile {
  _PausedHandle(this.handle, this.mode, this.pause);

  final RandomAccessFile handle;
  final FileMode mode;
  final PausedFileOverride pause;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    await pause.beforeWrite?.call(buffer);
    return handle.writeFrom(buffer, start, end);
  }

  @override
  Future<int> length() => handle.length();
  @override
  Future<Uint8List> read(int count) async {
    if (mode == FileMode.read) await pause.beforeRead?.call();
    return handle.read(count);
  }

  @override
  Future<RandomAccessFile> setPosition(int position) =>
      handle.setPosition(position);
  @override
  Future<RandomAccessFile> truncate(int length) => handle.truncate(length);
  @override
  Future<RandomAccessFile> flush() => handle.flush();
  @override
  Future<void> close() => handle.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
