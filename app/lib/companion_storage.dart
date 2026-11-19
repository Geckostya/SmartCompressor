import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'companion_limits.dart';
import 'companion_server.dart';
import 'sha256.dart';

String _newStoreId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _canonical(String path) =>
    Platform.isWindows ? path.replaceAll('\\', '/').toLowerCase() : path;

class CompanionStorageSettings {
  CompanionStorageSettings({
    required this.root,
    this.storeId,
    this.limits = const CompanionLimits(),
    this.keepAwake = false,
    this.deliveredDays = 0,
  }) {
    limits.validate();
    if (!File(root).isAbsolute ||
        root.length > 32700 ||
        (storeId != null && !RegExp(r'^[a-f0-9]{32}$').hasMatch(storeId!)) ||
        !const {0, 1, 7, 30}.contains(deliveredDays)) {
      throw const FormatException('Invalid companion settings');
    }
  }
  final String root;
  final String? storeId;
  final CompanionLimits limits;
  final bool keepAwake;
  final int deliveredDays;
  factory CompanionStorageSettings.fromJson(Map<String, dynamic> data) {
    if (!const [1, 2].contains(data['schema']) ||
        data['root'] is! String ||
        data['storeId'] is! String ||
        data['quotaBytes'] is! int ||
        data['reserveBytes'] is! int ||
        data['keepAwake'] is! bool ||
        data['deliveredDays'] is! int) {
      throw const FormatException('Unreadable companion settings');
    }
    return CompanionStorageSettings(
      root: data['root'] as String,
      storeId: data['storeId'] as String,
      limits: CompanionLimits(
        // Schema 1 silently imposed the old 1 GiB default. Schema 2 records
        // explicit optional user quotas; zero means admission by free space.
        quotaBytes: data['schema'] == 1 && data['quotaBytes'] == 1024 * mebibyte
            ? 0
            : data['quotaBytes'] as int,
        reserveBytes: data['reserveBytes'] as int,
      ),
      keepAwake: data['keepAwake'] as bool,
      deliveredDays: data['deliveredDays'] as int,
    );
  }
  Map<String, dynamic> toJson() => {
    'schema': 2,
    'root': root,
    'storeId': storeId,
    'quotaBytes': limits.quotaBytes,
    'reserveBytes': limits.reserveBytes,
    'keepAwake': keepAwake,
    'deliveredDays': deliveredDays,
  };
  CompanionStorageSettings withRoot(String path, String id) =>
      CompanionStorageSettings(
        root: path,
        storeId: id,
        limits: limits,
        keepAwake: keepAwake,
        deliveredDays: deliveredDays,
      );
}

void _atomicSettings(File file, Map<String, dynamic> value) {
  final temporary = File('${file.path}.${_newStoreId()}.tmp');
  try {
    temporary.writeAsStringSync(jsonEncode(value), flush: true);
    temporary.renameSync(file.path);
  } finally {
    if (temporary.existsSync()) temporary.deleteSync();
  }
}

class CompanionStorage extends ChangeNotifier {
  CompanionStorage({
    required this.settingsDirectory,
    required String defaultRoot,
    required this.worker,
  }) : value = CompanionStorageSettings(
         root: Directory(defaultRoot).absolute.path,
       );
  factory CompanionStorage.windows() {
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null) throw StateError('LOCALAPPDATA недоступен');
    return CompanionStorage(
      settingsDirectory: Directory('$local/SmartCompressor'),
      defaultRoot: '$local/SmartCompressor/companion',
      worker:
          '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe',
    );
  }
  final Directory settingsDirectory;
  final String worker;
  CompanionStorageSettings value;
  CompanionServer? server;
  RandomAccessFile? _settingsLock;
  Timer? _cleanup;
  bool _legacyPending = false;
  bool initialized = false, busy = false, _closed = false, _readable = false;
  String? error, notice;
  int? freeBytes;
  File get _file => File('${settingsDirectory.path}/companion-settings.json');
  bool get needsSetup =>
      initialized && _readable && value.storeId == null && !_legacyPending;
  bool get canConfigure => initialized && _readable && !busy && !_closed;
  CompanionServer _make(CompanionStorageSettings settings) => CompanionServer(
    root: Directory(settings.root),
    worker: worker,
    expectedStoreId: settings.storeId,
    limits: settings.limits,
    onChange: () {
      if (!_closed) notifyListeners();
    },
  );

  Future<CompanionServer> _load(CompanionStorageSettings settings) async {
    final opened = _make(settings);
    try {
      await opened.loadStorage();
      if (_closed) throw StateError('Хранилище закрыто.');
      return opened;
    } catch (_) {
      await opened.close();
      rethrow;
    }
  }

  Future<void> initialize() async {
    if (initialized || busy || _closed) return;
    busy = true;
    try {
      settingsDirectory.createSync(recursive: true);
      final lock = File('${settingsDirectory.path}/companion-settings.lock')
          .openSync(mode: FileMode.append);
      try {
        lock.lockSync(FileLock.exclusive);
        _settingsLock = lock;
      } catch (_) {
        lock.closeSync();
        rethrow;
      }
      final settingsType = FileSystemEntity.typeSync(
        _file.path,
        followLinks: false,
      );
      if (settingsType != FileSystemEntityType.notFound &&
          settingsType != FileSystemEntityType.file) {
        throw const FormatException('Invalid settings file');
      }
      if (_file.existsSync()) {
        if (_file.lengthSync() > 16384) {
          throw const FormatException('Settings too large');
        }
        value = CompanionStorageSettings.fromJson(
          jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>,
        );
        _readable = true;
        server = await _load(value);
      } else {
        _readable = true;
        final legacy = Directory(value.root);
        if (legacy.existsSync() &&
            legacy.listSync(followLinks: false).isNotEmpty) {
          _legacyPending = true;
          await _claim(legacy, legacy: true);
          _legacyPending = false;
        }
      }
      _cleanup = Timer.periodic(const Duration(minutes: 1), (_) => _prune());
      _prune();
    } catch (_) {
      error = _readable
          ? 'Хранилище недоступно. Верните выбранный диск или укажите прежнюю папку. Новая пустая папка не создаётся.'
          : 'Настройки недоступны. Закройте другую копию спутника и проверьте доступ к служебной папке.';
    } finally {
      initialized = true;
      busy = false;
      if (!_closed) notifyListeners();
    }
  }

  void _prune() {
    if (_closed ||
        busy ||
        server?.storageLoaded != true ||
        value.deliveredDays == 0) {
      return;
    }
    try {
      server!.clearExpiredDelivered(value.deliveredDays);
    } on FileSystemException {
      error = 'Автоочистка не завершилась. Проверьте доступ к хранилищу.';
      notifyListeners();
    } on StateError {
      error = 'Автоочистка ждёт доступного хранилища.';
      notifyListeners();
    }
  }

  Future<void> _claim(Directory root, {bool legacy = false}) async {
    if (FileSystemEntity.typeSync(root.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FormatException('Нужна обычная локальная папка');
    }
    root.createSync(recursive: true);
    final canonical = root.resolveSymbolicLinksSync();
    final marker = File('$canonical/store.json');
    String id;
    if (marker.existsSync()) {
      if (marker.lengthSync() > 1024) {
        throw const FormatException('Invalid store identity');
      }
      final identity = jsonDecode(marker.readAsStringSync());
      if (identity is! Map<String, dynamic> ||
          identity['schema'] != 1 ||
          identity['id'] is! String) {
        throw const FormatException('Invalid store identity');
      }
      id = identity['id'] as String;
    } else {
      if (!legacy && root.listSync(followLinks: false).isNotEmpty) {
        throw StateError('Выберите пустую папку для нового хранилища.');
      }
      id = _newStoreId();
    }
    final next = value.withRoot(canonical, id);
    final opened = CompanionServer(
      root: Directory(canonical),
      worker: worker,
      limits: next.limits,
    );
    try {
      await opened.loadStorage();
      if (_closed) throw StateError('Хранилище закрыто.');
      _atomicSettings(marker, {'schema': 1, 'id': id});
      _atomicSettings(_file, next.toJson());
      value = next;
    } finally {
      await opened.close();
    }
    server = await _load(value);
  }

  Future<bool> _perform(Future<void> Function() action) async {
    if (!canConfigure) return false;
    busy = true;
    error = null;
    notice = null;
    notifyListeners();
    try {
      await action();
      return true;
    } on StateError catch (e) {
      error = e.message;
    } on FormatException {
      error = 'Папка или настройки не подходят. Проверьте выбранные значения.';
    } on FileSystemException {
      error = 'Операция не завершилась. Проверьте доступ и свободное место. Прежняя настройка сохранена.';
    } finally {
      busy = false;
      if (!_closed) notifyListeners();
    }
    return false;
  }

  Future<bool> useDefault() => _perform(() async {
    if (value.storeId != null) throw StateError('Хранилище уже выбрано.');
    if (_legacyPending) {
      throw StateError('Сначала восстановите прежний журнал хранилища.');
    }
    await _claim(Directory(value.root));
  });
  Future<bool> chooseParent(String path) => _perform(() async {
    final parent = Directory(path);
    if (!File(path).isAbsolute || !parent.existsSync()) {
      throw StateError('Выберите существующую папку.');
    }
    final target = Directory(
      '${parent.resolveSymbolicLinksSync()}/SmartCompressor',
    );
    if (value.storeId == null) {
      if (_legacyPending) {
        throw StateError('Сначала восстановите прежний журнал хранилища.');
      }
      await _claim(target);
      return;
    }
    final previous = server;
    if (previous == null || !previous.storageLoaded) {
      throw StateError(
        'Сначала восстановите доступ к прежнему хранилищу. Для смены буквы диска используйте «Указать прежнюю папку».',
      );
    }
    if (!previous.canMoveStore) {
      throw StateError(
        'Выключите приём, доставьте или отмените незавершённые задания и очистите рабочие файлы.',
      );
    }
    final oldRoot = previous.root.resolveSymbolicLinksSync(),
        newRoot = target.absolute.path;
    final oldKey = _canonical(oldRoot), newKey = _canonical(newRoot);
    if (newKey == oldKey) return;
    if (newKey.startsWith('$oldKey/') || oldKey.startsWith('$newKey/')) {
      throw StateError(
        'Новое хранилище не должно находиться внутри прежнего или содержать его.',
      );
    }
    if (target.existsSync() && target.listSync(followLinks: false).isNotEmpty) {
      throw StateError(
        'Папка SmartCompressor уже занята. Выберите другое место.',
      );
    }
    final oldSettings = value;
    final stage = Directory(
      '${parent.path}/.SmartCompressor-move-${_newStoreId()}',
    );
    await previous.close();
    server = null;
    CompanionServer? opened;
    try {
      if (!previous.canMoveStore) {
        throw StateError(
          'После остановки осталось незавершённое задание. Доставьте или отмените его перед переносом.',
        );
      }
      stage.createSync();
      await _copyVerified(Directory(oldRoot), stage);
      if (target.existsSync()) target.deleteSync();
      final selectedParent = _canonical(parent.resolveSymbolicLinksSync());
      if (_canonical(stage.parent.resolveSymbolicLinksSync()) !=
              selectedParent ||
          _canonical(target.parent.resolveSymbolicLinksSync()) !=
              selectedParent) {
        throw const FileSystemException('Destination directory changed');
      }
      stage.renameSync(target.path);
      final next = value.withRoot(
        target.resolveSymbolicLinksSync(),
        value.storeId!,
      );
      opened = await _load(next);
      _atomicSettings(_file, next.toJson());
      value = next;
      server = opened;
      notice =
          'Папка изменена. Журнал и сопряжение сохранены. Прежняя служебная папка оставлена: $oldRoot. Её можно переместить в корзину вручную.';
    } catch (_) {
      await opened?.close();
      value = oldSettings;
      if (!_closed) server = await _load(oldSettings);
      rethrow;
    }
  });
  Future<void> _copyVerified(Directory source, Directory target) async {
    for (final entry in source.listSync(followLinks: false)) {
      final name = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      if (name == 'lock') continue;
      final type = FileSystemEntity.typeSync(entry.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        final child = Directory('${target.path}/$name')..createSync();
        await _copyVerified(Directory(entry.path), child);
      } else if (type == FileSystemEntityType.file) {
        final input = File(entry.path), output = File('${target.path}/$name');
        final before = await _hash(input);
        await input.copy(output.path);
        final written = output.openSync(mode: FileMode.append);
        try {
          written.flushSync();
        } finally {
          written.closeSync();
        }
        if (before != await _hash(output) || before != await _hash(input)) {
          throw const FileSystemException('Store changed while copying');
        }
      } else {
        throw const FileSystemException(
          'Store contains a link or unsupported entry',
        );
      }
    }
  }

  Future<String> _hash(File file) async {
    final hash = Sha256();
    await for (final bytes in file.openRead()) {
      hash.add(bytes);
    }
    return hash.close();
  }

  bool get _currentStoreReachable {
    if (server?.storageLoaded != true) return false;
    try {
      final marker = File('${value.root}/store.json');
      if (!marker.existsSync() || marker.lengthSync() > 1024) return false;
      final identity = jsonDecode(marker.readAsStringSync());
      return identity is Map<String, dynamic> &&
          identity['schema'] == 1 &&
          identity['id'] == value.storeId &&
          File('${value.root}/journal.jsonl').existsSync();
    } on Object {
      return false;
    }
  }

  Future<bool> locateExisting(String root) => _perform(() async {
    if (value.storeId == null) {
      throw StateError('Сначала выберите новое хранилище.');
    }
    if (server?.online == true || server?.hasActiveWork == true) {
      throw StateError('Сначала выключите приём.');
    }
    if (_currentStoreReachable) {
      throw StateError(
        'Текущее хранилище доступно. Для смены места используйте проверенный перенос в другую папку.',
      );
    }
    final candidate = Directory(root);
    if (!File(root).isAbsolute || !candidate.existsSync()) {
      throw StateError('Прежняя папка недоступна.');
    }
    final next = value.withRoot(
      candidate.resolveSymbolicLinksSync(),
      value.storeId!,
    );
    await server?.close();
    server = null;
    CompanionServer? opened;
    try {
      opened = await _load(next);
      _atomicSettings(_file, next.toJson());
      value = next;
      server = opened;
    } catch (_) {
      await opened?.close();
      rethrow;
    }
  });
  Future<void> retryInitialization() async {
    if (busy || _closed) return;
    await server?.close();
    server = null;
    _settingsLock?.closeSync();
    _settingsLock = null;
    initialized = false;
    _readable = false;
    error = null;
    await initialize();
  }

  Future<bool> reopen() => _perform(() async {
    if (value.storeId == null) throw StateError('Выберите хранилище.');
    await server?.close();
    server = null;
    server = await _load(value);
  });
  Future<bool> saveOptions({
    required CompanionLimits limits,
    required bool keepAwake,
    required int deliveredDays,
  }) => _perform(() async {
    if (value.storeId == null) throw StateError('Сначала выберите хранилище.');
    final next = CompanionStorageSettings(
      root: value.root,
      storeId: value.storeId,
      limits: limits,
      keepAwake: keepAwake,
      deliveredDays: deliveredDays,
    );
    _atomicSettings(_file, next.toJson());
    value = next;
    server?.updateLimits(limits);
  });
  Future<void> refreshSpace() async {
    try {
      freeBytes = await server?.availableBytes();
    } catch (_) {
      freeBytes = null;
    }
    if (!_closed) notifyListeners();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _cleanup?.cancel();
    try {
      await server?.close();
    } finally {
      _settingsLock?.closeSync();
      _settingsLock = null;
    }
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
