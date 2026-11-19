import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'companion_client.dart'
    show companionProtocolVersion, isCompanionLanAddress;
import 'sha256.dart';
import 'media_limits.dart';
import 'device_identity.dart';
import 'live_progress.dart';
import 'storage_failure.dart';
import 'job_history.dart';
import 'companion_limits.dart';

typedef Json = Map<String, dynamic>;

const companionMaxFileBytes = maxMediaBytes;
const companionPort = 43851;
const companionQuotaBytes = 1024 * 1024 * 1024;
const _idle = Duration(seconds: 20);
final _id = RegExp(r'^[a-f0-9]{32}$');
final _digest = RegExp(r'^[a-f0-9]{64}$');
final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');
final _random = Random.secure();

String _secret() => base64Url
    .encode(List<int>.generate(32, (_) => _random.nextInt(256)))
    .replaceAll('=', '');

String _pem(String name, List<int> bytes) {
  final encoded = base64.encode(bytes);
  final lines = RegExp('.{1,64}').allMatches(encoded).map((m) => m[0]);
  return '-----BEGIN $name-----\n${lines.join('\n')}\n-----END $name-----\n';
}

bool _equal(String left, String right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var i = 0; i < left.length; i++) {
    difference |= left.codeUnitAt(i) ^ right.codeUnitAt(i);
  }
  return difference == 0;
}

Future<String> _fileDigest(File file) async {
  final hash = Sha256();
  await for (final bytes in file.openRead()) {
    hash.add(bytes);
  }
  return hash.close();
}

class _Failure implements Exception {
  const _Failure(this.code, [this.status = 409]);
  final String code;
  final int status;
}

final class _JournalReplay {
  final jobs = <String, Json>{};
  final hidden = <String>{};
  final usedPeers = <String>{};
  String? peer;
  String? phoneName;
  String computerName = 'Компьютер';
  bool acceptingNew = true;
  int length = 0;
  List<int> lastRecord = const [];

  static Future<_JournalReplay> read(
    String path,
    int length,
  ) => Isolate.run(() async {
    final state = _JournalReplay();
    await for (final record in completeJournalRecords(File(path), length)) {
      state.length += record.length;
      state.lastRecord = record;
      final entry = jsonDecode(utf8.decode(record)) as Json;
      if (entry.containsKey('peer')) {
        final peer = entry['peer'] as String?;
        // A historical repeated token cannot restore revoked access.
        state.peer = peer != null && state.usedPeers.add(peer) ? peer : null;
        state.phoneName = state.peer == null
            ? null
            : readDeviceName(entry['phoneName'], 'Телефон');
      } else if (entry.containsKey('computerName')) {
        state.computerName = readDeviceName(entry['computerName'], 'Компьютер');
      } else if (entry.containsKey('acceptingNew')) {
        state.acceptingNew = entry['acceptingNew'] as bool;
      } else if (entry.containsKey('hiddenHistory')) {
        state.hidden.addAll(historyIds(entry['hiddenHistory']));
      } else {
        final job = entry['job'] as Json;
        final id = job['id'] as String;
        if (!_id.hasMatch(id)) {
          throw const FormatException('Invalid stored job ID');
        }
        state.jobs[id] = job;
      }
    }
    return state;
  });
}

Future<DiagnosticReport> _readCompanionDiagnostics(
  String path,
  int length,
  Set<String> hidden,
) => Isolate.run(
  () => DiagnosticReport.fromJournalFile(
    File(path),
    length,
    companion: true,
    hidden: hidden,
  ),
);

/// Windows receiver. Only the paired peer can see, upload or acknowledge jobs.
/// The separate codec process sees generated paths inside this instance's store.
final class CompanionServer {
  CompanionServer({
    required this.root,
    required this.worker,
    this.onChange,
    this.expectedStoreId,
    CompanionLimits limits = const CompanionLimits(),
  }) : _limits = limits {
    limits.validate();
  }

  final String? expectedStoreId;
  CompanionLimits _limits;
  CompanionLimits get limits => _limits;
  void updateLimits(CompanionLimits value) {
    value.validate();
    _limits = value;
    onChange?.call();
  }

  Future<int> availableBytes() async {
    await loadStorage();
    final result = await _runWorker(['space', root.path]);
    return result['available'] as int;
  }

  /// Local UI only. A caller never supplies a path or a display name as a path.
  /// Recheck the managed location and content before handing it to a viewer.
  Future<File?> jobPreviewFile(String id, String sourceDigest) async {
    final job = _jobs[id];
    if (job == null || job['sha256'] != sourceDigest || !_id.hasMatch(id)) {
      return null;
    }
    try {
      var file = _managedFile(job, _input(job));
      var expected = sourceDigest;
      if (file == null) {
        if (job['resultCleared'] == true || job['resultSha256'] is! String) {
          return null;
        }
        file = _managedResult(job);
        expected = job['resultSha256'] as String;
      }
      if (file == null ||
          await file.length() > companionMaxFileBytes ||
          await _fileDigest(file) != expected) {
        return null;
      }
      return file;
    } catch (_) {
      return null;
    }
  }

  /// Local-only derivative. No media/thumbnail is added to network responses.
  Future<Uint8List?> jobThumbnail(String id, String sourceDigest) async {
    try {
      final file = await jobPreviewFile(id, sourceDigest);
      if (file == null) return null;
      final reply = await _runWorker(['thumbnail', file.path]);
      final value = reply['thumbnail'];
      if (value is! String || value.length > 132000) return null;
      final bytes = base64Decode(value);
      return bytes.length <= 96 * 1024 ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  bool get canMoveStore =>
      !online &&
      !hasActiveWork &&
      reservedBytes == 0 &&
      _jobs.values.every(
        (job) =>
            const {'delivered', 'cancelled', 'failed'}.contains(job['state']) ||
            (job['state'] == 'ready' && job['resultCleared'] == true),
      );

  factory CompanionServer.windows({void Function()? onChange}) {
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null) throw StateError('Missing LOCALAPPDATA');
    return CompanionServer(
      root: Directory('$local/SmartCompressor/companion'),
      worker:
          '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe',
      onChange: onChange,
    );
  }

  final Directory root;
  final String worker;
  String? _performanceStamp, _performanceProfile;
  final _performanceClock = Stopwatch()..start();
  final _performanceProgress = <String, Json>{};

  Future<String?> _performanceIdentity() async {
    try {
      final executable = File(worker);
      final stat = await executable.stat();
      final location = await root.resolveSymbolicLinks();
      final workerLocation = await executable.resolveSymbolicLinks();
      final stamp =
          '$location:$workerLocation:${stat.size}:${stat.modified.microsecondsSinceEpoch}';
      if (_performanceStamp != stamp) {
        final binary = await _fileDigest(executable);
        _performanceProfile = Sha256.of(
          utf8.encode(
            'eta-pc-v2:$location:$workerLocation:$binary:${Platform.operatingSystemVersion}',
          ),
        );
        _performanceStamp = stamp;
      }
      return _performanceProfile;
    } on Object {
      return null;
    }
  }

  final void Function()? onChange;
  final _jobs = <String, Json>{};
  final _verificationBytes = <String, Map<Object, int>>{};
  Map<String, int>? _lastEncoderMemory;

  /// Local read-only diagnostic. Never sent to a peer or written to the journal.
  Map<String, int>? get lastEncoderMemory => _lastEncoderMemory;
  static const _storageWaitReasons = {
    'no_space',
    'storage_error',
    'resource_limit',
    'worker_unavailable',
    'worker_limits_unavailable',
    'worker_stopped',
    'worker_stalled',
  };

  final _unwrittenStorageWait = <String, String>{};
  final _retainedInputs = <String, int>{};
  final _hiddenHistory = <String>{};
  final _usedPeerHashes = <String>{};
  final _receiving =
      <String, ({StreamIterator<List<int>> reader, Future<void> finished})>{};
  final _returning = <String, Set<StreamIterator<List<int>>>>{};
  final _requests = <Future<void>>{};
  HttpServer? _server;
  RandomAccessFile? _lock;
  RandomAccessFile? _journalHandle;
  String? _journalTarget;
  int _journalLength = 0;
  List<int> _lastJournalRecord = const [];
  File get _journal => File('${root.path}/journal.jsonl');
  String? _peer;
  String _computerName = 'Компьютер';
  String? _phoneName;
  String get computerName => _computerName;
  String? get phoneName => paired ? _phoneName ?? 'Телефон' : null;
  String? get certificateDigest {
    if (_fingerprint != null) return _fingerprint;
    final file = File('${root.path}/identity/cert.der');
    try {
      if (file.lengthSync() > 16 * 1024) return null;
      return Sha256.of(file.readAsBytesSync());
    } on FileSystemException {
      return null;
    }
  }

  String? get pairingId {
    final pin = certificateDigest;
    return pin == null || _peer == null ? null : pairingIdentity(pin, _peer!);
  }

  Future<void> renameComputer(String name) async {
    final validated = readDeviceName(name, 'Компьютер');
    await loadStorage();
    _append({'computerName': validated});
    _computerName = validated;
    _invitationHash = null;
    _invitationAge.stop();
    onChange?.call();
  }

  String? _invitationHash;
  final _invitationAge = Stopwatch();
  int _failedPairs = 0;
  String? _fingerprint;
  Process? _encoder;
  String? _active;
  Future<void>? _draining;
  Future<void>? _closing;
  Future<void>? _opening;
  bool _closed = false;
  bool _acceptingNew = true;

  bool get online => _server != null;
  bool get paired => _peer != null;
  bool get storageLoaded => _lock != null;
  bool get acceptingNew => _acceptingNew;
  bool get hasActiveWork =>
      _active != null || _receiving.isNotEmpty || _returning.isNotEmpty;
  int get reservedBytes => _jobs.values.fold(0, (sum, job) {
    final retainedInput = _retainedInputs[job['id']] ?? 0;
    return switch (job['state']) {
      'cancelled' => addMediaBytes(
        addMediaBytes(addMediaBytes(sum, retainedInput), _retainedBytes(job)),
        _retainedPartialBytes(job),
      ),
      'failed' => addMediaBytes(sum, retainedInput),
      'ready' || 'delivered' => addMediaBytes(
        addMediaBytes(sum, _retainedBytes(job)),
        retainedInput,
      ),
      _ => addMediaBytes(
        addMediaBytes(sum, job['bytes'] as int),
        mediaOutputBudget(job['bytes'] as int),
      ),
    };
  });
  List<Json> get jobs => _jobs.values
      .toList()
      .reversed
      .map(
        (job) => {
          ..._public(job),
          if (_receiving.containsKey(job['id']) && job['state'] != 'cancelled')
            'state': 'receiving',
          if (job['resultBytes'] != null) 'retainedBytes': _retainedBytes(job),
          if (_returning.containsKey(job['id'])) 'returning': true,
        },
      )
      .toList();
  Iterable<Json> get visibleJobs => jobs.where(
    (job) =>
        !_hiddenHistory.contains(job['id']) ||
        (job['retainedBytes'] as int? ?? 0) > 0,
  );
  Set<String> get clearableHistory => {
    for (final job in _jobs.values)
      if (!_hiddenHistory.contains(job['id']) &&
          const {'delivered', 'cancelled', 'failed'}.contains(job['state']))
        job['id'] as String,
  };
  Uri? get address => _server == null
      ? null
      : Uri(
          scheme: 'https',
          host: _server!.address.address,
          port: _server!.port,
        );

  Future<void> start(InternetAddress ip, {int port = 0}) async {
    if (_closed || online) throw StateError('Receiver state');
    if (!ip.isLoopback && !isCompanionLanAddress(ip)) {
      throw const _Failure('local_address_required');
    }
    await loadStorage();
    final identity = Directory('${root.path}/identity');
    if (!identity.existsSync()) {
      final temporary = await root.createTemp('identity-');
      try {
        await _runWorker(['identity', temporary.path]);
        await temporary.rename(identity.path);
      } finally {
        if (await temporary.exists()) await temporary.delete(recursive: true);
      }
    }
    final cert = await File('${identity.path}/cert.der').readAsBytes();
    final protectedKey = await _runWorker(['unlock', identity.path]);
    final key = base64.decode(protectedKey['key'] as String);
    final context = SecurityContext(withTrustedRoots: false);
    try {
      context.useCertificateChainBytes(ascii.encode(_pem('CERTIFICATE', cert)));
      context.usePrivateKeyBytes(ascii.encode(_pem('PRIVATE KEY', key)));
    } finally {
      key.fillRange(0, key.length, 0);
    }
    _fingerprint = Sha256.of(cert);
    for (final job in _jobs.values.toList()) {
      if (job['state'] != 'awaiting_input' || job['owner'] != _peer) continue;
      try {
        await _recoverUpload(job);
      } on FileSystemException {
        // This job can be reconciled again when the volume is available.
      }
    }
    await _recoverRetainedInputs();
    final server = await HttpServer.bindSecure(
      ip,
      port,
      context,
      shared: false,
    );
    server.idleTimeout = _idle;
    if (_closed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen((request) {
      late final Future<void> operation;
      operation = _handle(request)
          .whenComplete(() => _requests.remove(operation));
      _requests.add(operation);
    });
    _schedule();
    onChange?.call();
  }

  Future<void> stop() async {
    final previous = _server;
    _server = null;
    _invitationHash = null;
    _invitationAge.stop();
    await previous?.close(force: true);
    onChange?.call();
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    try {
      try {
        await _opening;
      } on Object {
        // Opening closes any unadopted handles itself.
      }
      await stop();
    } finally {
      _encoder?.kill();
      try {
        await Future.wait([..._requests, ?_draining]);
      } finally {
        final lock = _lock;
        final journal = _journalHandle;
        _lock = null;
        _journalHandle = null;
        _journalTarget = null;
        try {
          await journal?.close();
        } finally {
          await lock?.close();
        }
      }
    }
  }

  String invite() {
    if (!online || paired) {
      throw StateError('Receiver is unavailable for pairing');
    }
    final secret = _secret();
    _invitationHash = Sha256.of(ascii.encode(secret));
    _invitationAge
      ..reset()
      ..start();
    _failedPairs = 0;
    final payload = jsonEncode({
      'address': address.toString(),
      'pin': _fingerprint,
      'computerName': _computerName,
      'code': secret,
    });
    return 'sc1.${base64Url.encode(utf8.encode(payload))}';
  }

  Future<void> revoke() async {
    await stop();
    if (_peer == null) return;
    _append({'peer': null});
    _peer = null;
    _phoneName = null;
    onChange?.call();
  }

  Future<void> loadStorage() async {
    if (_closed) throw StateError('Receiver state');
    if (storageLoaded) return;
    final opening = _opening ??= _openStore();
    try {
      await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
  }

  static bool canCancelJob(Json job) =>
      const {
        'awaiting_input',
        'receiving',
        'queued',
        'encoding',
        'storage_wait',
      }.contains(job['state']) ||
      (job['state'] == 'ready' && job['returning'] == true);

  Future<Json> cancelJob(String id) async {
    await loadStorage();
    final job = _jobs[id];
    if (job == null) throw StateError('Задание недоступно.');
    if (job['state'] != 'cancelled' &&
        !canCancelJob({...job, 'returning': _returning.containsKey(id)})) {
      throw StateError(switch (job['state']) {
        'delivered' => 'Телефон уже подтвердил сохранение этой копии.',
        'ready' => 'Копия уже готова на ПК. Проверьте результат или очистите её отдельно.',
        _ => 'Задание уже завершено. Проверьте его состояние.',
      });
    }
    return _public(await _cancelJob(job));
  }

  void clearHistory(Set<String> confirmed) {
    if (!storageLoaded) throw StateError('Хранилище не открыто');
    final ids = clearableHistory.intersection(confirmed);
    if (ids.isEmpty) return;
    _append({'hiddenHistory': ids.toList()});
    _hiddenHistory.addAll(ids);
    onChange?.call();
  }

  Future<DiagnosticReport> diagnosticReport() async {
    if (!storageLoaded) throw StateError('Хранилище не открыто');
    return _readCompanionDiagnostics(
      _journal.path,
      _journalLength,
      Set.of(_hiddenHistory),
    );
  }

  Future<void> acceptNew(bool enabled) async {
    await loadStorage();
    if (_acceptingNew == enabled) return;
    _append({'acceptingNew': enabled});
    _acceptingNew = enabled;
    onChange?.call();
  }

  void clearResult(String id) {
    final job = _jobs[id];
    if (job == null ||
        (job['state'] != 'ready' && job['state'] != 'delivered')) {
      throw StateError('Для этого задания нет готовой копии на ПК.');
    }
    if (_returning.containsKey(id)) {
      throw StateError('Дождитесь завершения передачи на телефон.');
    }
    final result = _managedResult(job);
    if (job['resultCleared'] != true) _record(job, {'resultCleared': true});
    if (result != null) result.deleteSync();
    onChange?.call();
  }

  Set<String> get clearableWorkingJobs => {
    for (final job in _jobs.values)
      if (const {'delivered', 'cancelled', 'failed'}.contains(job['state']) &&
          ((_retainedInputs[job['id']] ?? 0) > 0 ||
              _retainedPartialBytes(job) > 0 ||
              _retainedBytes(job) > 0))
        job['id'] as String,
  };

  Future<void> clearWorkingFiles(Set<String> confirmed) async {
    await loadStorage();
    if (hasActiveWork) {
      throw StateError('Дождитесь окончания текущих передач и обработки.');
    }
    for (final id in clearableWorkingJobs.intersection(confirmed)) {
      final job = _jobs[id]!;
      _record(job, {'workingFilesCleared': true, 'resultCleared': true});
      _removeWorkingFiles(_jobs[id]!);
    }
    onChange?.call();
  }

  void _removeWorkingFiles(Json job) {
    for (final file in [
      _input(job),
      _partial(job),
      _result(job),
      _resultCheckpoint(job),
    ]) {
      _managedFile(job, file)?.deleteSync();
    }
    _retainedInputs.remove(job['id']);
  }

  int clearExpiredDelivered(int days, {DateTime? now}) {
    if (days == 0) return 0;
    if (!const {1, 7, 30}.contains(days)) throw ArgumentError.value(days);
    final current = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final cutoff = current - Duration(days: days).inMilliseconds;
    final eligible = _jobs.values
        .where(
          (job) =>
              job['state'] == 'delivered' &&
              job['resultCleared'] != true &&
              job['deliveredAt'] is int &&
              (job['deliveredAt'] as int) > 0 &&
              (job['deliveredAt'] as int) <= cutoff &&
              !_returning.containsKey(job['id']),
        )
        .take(16)
        .toList();
    for (final job in eligible) {
      clearResult(job['id'] as String);
    }
    return eligible.length;
  }

  Future<void> _openStore() async {
    if (expectedStoreId != null) {
      final marker = File('${root.path}/store.json');
      final identity = await marker.exists() && await marker.length() <= 1024
          ? jsonDecode(await marker.readAsString())
          : null;
      if (!root.existsSync() ||
          identity is! Json ||
          identity['schema'] != 1 ||
          identity['id'] != expectedStoreId ||
          !_journal.existsSync()) {
        throw FileSystemException(
          'Выбранное хранилище недоступно или заменено',
          root.path,
        );
      }
    }
    await root.create(recursive: true);
    final lock = await File('${root.path}/lock').open(mode: FileMode.append);
    RandomAccessFile? journal;
    try {
      await lock.lock(FileLock.exclusive);
      if ((!_journal.existsSync() || _journal.lengthSync() == 0) &&
          root
              .listSync(followLinks: false)
              .any(
                (entry) =>
                    entry is Directory &&
                    _id.hasMatch(
                      entry.uri.pathSegments.lastWhere(
                        (part) => part.isNotEmpty,
                      ),
                    ),
              )) {
        throw FileSystemException(
          'Existing jobs have no journal',
          _journal.path,
        );
      }
      final file = journal = await _journal.open(mode: FileMode.append);
      final target = await _journal.resolveSymbolicLinks();
      final length = await file.length();
      final replay = await _JournalReplay.read(target, length);
      if (_closed) throw StateError('Receiver state');
      if (await file.length() != length ||
          await _journal.resolveSymbolicLinks() != target ||
          (replay.length == length &&
              !_matchesJournal(file, length, replay.lastRecord))) {
        throw FileSystemException('Companion journal changed', target);
      }
      if (replay.length != length) {
        await file.truncate(replay.length);
        await file.flush();
      }
      final temporaryMedia = RegExp(
        r'^(input|result|[A-Za-z0-9_-]{43})\.(jpg|mp4)$',
      );
      for (final job in replay.jobs.values.where(
        (job) => job['state'] == 'cancelled',
      )) {
        final folder = _folder(job);
        if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          continue;
        }
        await for (final entry in folder.list(followLinks: false)) {
          if (entry is! File) continue;
          final name = entry.uri.pathSegments.last;
          if (name == 'upload.part' ||
              name == 'result.prepared' ||
              temporaryMedia.hasMatch(name)) {
            _delete(entry);
          }
        }
      }
      for (final job in replay.jobs.values.where(
        (job) => job['resultCleared'] == true,
      )) {
        try {
          await _managedResult(job)?.delete();
        } on FileSystemException {
          // The confirmed removal can be retried once the storage is available.
        }
      }
      for (final job in replay.jobs.values.where(
        (job) =>
            job['workingFilesCleared'] == true &&
            const {'delivered', 'cancelled', 'failed'}.contains(job['state']),
      )) {
        try {
          _removeWorkingFiles(job);
        } on FileSystemException {
          /* retry after access is restored */
        }
      }
      final retainedInputs = <String, int>{};
      for (final job in replay.jobs.values) {
        if (const {
          'ready',
          'delivered',
          'cancelled',
          'failed',
        }.contains(job['state'])) {
          final id = job['id'] as String;
          try {
            final input = _managedFile(job, _input(job));
            if (input != null) retainedInputs[id] = await input.length();
          } on FileSystemException {
            retainedInputs[id] = job['bytes'] as int;
          }
        }
      }
      if (_closed) throw StateError('Receiver state');
      _jobs.addAll(replay.jobs);
      _hiddenHistory.addAll(replay.hidden);
      _usedPeerHashes.addAll(replay.usedPeers);
      _retainedInputs.addAll(retainedInputs);
      _peer = replay.peer;
      _phoneName = replay.phoneName;
      _computerName = replay.computerName;
      _acceptingNew = replay.acceptingNew;
      _journalHandle = file;
      _journalTarget = target;
      _journalLength = replay.length;
      _lastJournalRecord = replay.lastRecord;
      _lock = lock;
    } catch (error) {
      try {
        await journal?.close();
      } finally {
        await lock.close();
      }
      if (error is TypeError) {
        throw const FormatException('Invalid companion journal');
      }
      rethrow;
    }
  }

  void _append(Json entry) {
    // Reopening in append mode could create a new journal at a disconnected
    // or redirected path. Write only to the journal opened with the store lock.
    final file = _journalHandle!;
    if (!FileSystemEntity.identicalSync(_journal.path, _journalTarget!)) {
      throw FileSystemException('Companion journal moved', _journal.path);
    }
    final offset = _journalLength;
    if (!_matchesJournal(file, offset, _lastJournalRecord) ||
        !_matchesJournalPath(offset, _lastJournalRecord)) {
      throw FileSystemException('Companion journal changed', _journal.path);
    }
    final record = utf8.encode('${jsonEncode(entry)}\n');
    file.setPositionSync(offset);
    try {
      file.writeFromSync(record);
      file.flushSync();
      if (!_matchesJournalPath(offset + record.length, record)) {
        throw FileSystemException('Companion journal changed', _journal.path);
      }
    } on FileSystemException {
      file.truncateSync(offset);
      file.flushSync();
      rethrow;
    }
    _journalLength = offset + record.length;
    _lastJournalRecord = record;
  }

  bool _matchesJournalPath(int length, List<int> lastRecord) {
    final current = _journal.openSync();
    try {
      return _matchesJournal(current, length, lastRecord);
    } finally {
      current.closeSync();
    }
  }

  bool _matchesJournal(
    RandomAccessFile file,
    int length,
    List<int> lastRecord,
  ) {
    if (file.lengthSync() != length) return false;
    file.setPositionSync(length - lastRecord.length);
    final actual = file.readSync(lastRecord.length);
    if (actual.length != lastRecord.length) return false;
    for (var i = 0; i < lastRecord.length; i++) {
      if (actual[i] != lastRecord[i]) return false;
    }
    return true;
  }

  Json _record(Json job, Json change) {
    final updated = {
      ...job,
      ...change,
      if (change['state'] != null &&
          !const {'delivered', 'cancelled', 'failed'}.contains(change['state']))
        'workingFilesCleared': false,
      if (const {'awaiting_input', 'queued'}.contains(change['state']))
        'resultCleared': false,
    };
    _append({'job': updated});
    _jobs[updated['id'] as String] = updated;
    onChange?.call();
    return updated;
  }

  Directory _folder(Json job) => Directory('${root.path}/${job['id']}');
  String _extension(Json job) => job['mime'] == 'image/jpeg' ? 'jpg' : 'mp4';
  File _input(Json job) =>
      File('${_folder(job).path}/input.${_extension(job)}');
  File _result(Json job) =>
      File('${_folder(job).path}/result.${_extension(job)}');

  File _partial(Json job) => File('${_folder(job).path}/upload.part');

  int _retainedPartialBytes(Json job) {
    final expected = job['bytes'] as int;
    if (expected == 0) return 0;
    try {
      return _managedFile(job, _partial(job))?.lengthSync() ?? 0;
    } on FileSystemException {
      return expected;
    }
  }

  int _retainedBytes(Json job) {
    final bytes = job['resultBytes'] as int? ?? 0;
    if (bytes == 0) return 0;
    if (job['state'] != 'cancelled' && job['resultCleared'] != true) {
      return bytes;
    }
    try {
      return _managedResult(job) == null ? 0 : bytes;
    } on FileSystemException {
      return bytes;
    }
  }

  File? _managedResult(Json job) => _managedFile(job, _result(job));

  File? _managedFile(Json job, File file) {
    final folder = _folder(job);
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    final expected =
        '${root.resolveSymbolicLinksSync()}${Platform.pathSeparator}${job['id']}';
    if (type != FileSystemEntityType.file ||
        folder.resolveSymbolicLinksSync() != expected) {
      throw FileSystemException('File outside the managed store', file.path);
    }
    return file;
  }

  File _resultCheckpoint(Json job) =>
      File('${_folder(job).path}/result.prepared');

  Future<bool> _matchesStoredFile(
    Json job,
    File file,
    int bytes,
    String digest,
  ) async =>
      _managedFile(job, file) != null &&
      await file.length() == bytes &&
      _equal(await _fileDigest(file), digest);

  Future<Json> _recoverUpload(Json job) async {
    final id = job['id'] as String;
    if (_receiving.containsKey(id)) return _jobs[id]!;
    final complete = await _matchesStoredFile(
      job,
      _input(job),
      job['bytes'] as int,
      job['sha256'] as String,
    );
    final current = _jobs[id]!;
    if (!complete ||
        _closed ||
        !identical(job, current) ||
        _receiving.containsKey(id) ||
        _peer != job['owner']) {
      return current;
    }
    return _record(job, {'state': 'queued'});
  }

  Future<bool> _recoverPreparedResult(Json job) async {
    final checkpoint = _resultCheckpoint(job);
    if (_managedFile(job, checkpoint) == null) return false;
    Object? prepared;
    if (await checkpoint.length() <= 1024) {
      try {
        prepared = jsonDecode(await checkpoint.readAsString());
      } on FormatException {
        // A torn checkpoint cannot authorize publishing a result.
      }
    }
    if (prepared is! Map ||
        prepared['file'] is! String ||
        prepared['bytes'] is! int ||
        prepared['sha256'] is! String) {
      _delete(checkpoint);
      return false;
    }
    final name = prepared['file'] as String;
    final bytes = prepared['bytes'] as int;
    final digest = prepared['sha256'] as String;
    final fileName = RegExp(r'^[A-Za-z0-9_-]{43}\.(jpg|mp4)$');
    if (!fileName.hasMatch(name) ||
        !name.endsWith('.${_extension(job)}') ||
        bytes < 1 ||
        bytes > companionMaxFileBytes ||
        !_digest.hasMatch(digest)) {
      _delete(checkpoint);
      return false;
    }
    final scratch = File('${_folder(job).path}/$name');
    final result = _result(job);
    final id = job['id'] as String;
    bool cancelled() => _jobs[id]!['state'] == 'cancelled';
    try {
      final verified = await _matchesStoredFile(job, result, bytes, digest)
          ? result
          : await _matchesStoredFile(job, scratch, bytes, digest)
          ? scratch
          : null;
      if (_closed || cancelled()) return true;
      if (verified == null) {
        _delete(scratch);
        _delete(checkpoint);
        return false;
      }
      final input = _input(job);
      if (!await _matchesStoredFile(
        job,
        input,
        job['bytes'] as int,
        job['sha256'] as String,
      )) {
        throw const _Failure('storage_error', 507);
      }
      if (_closed || cancelled()) return true;
      final valid = await _verifyPreparedMedia(job, input, verified, bytes);
      if (_closed || cancelled()) return true;
      if (!valid) {
        verified.deleteSync();
        _delete(scratch);
        checkpoint.deleteSync();
        return false;
      }
      _finishResult(job, verified, bytes, digest);
      _delete(scratch);
      return true;
    } finally {
      if (cancelled()) _delete(scratch);
    }
  }

  Future<bool> _verifyPreparedMedia(
    Json job,
    File input,
    File output,
    int bytes,
  ) async {
    try {
      final reply = await _runJobWorker(job['id'] as String, [
        'verify',
        input.path,
        output.path,
      ]);
      if (reply['bytes'] is! int ||
          reply['mime'] is! String ||
          reply['hasAudio'] is! bool) {
        throw const _Failure('storage_error', 507);
      }
      return reply['bytes'] == bytes &&
          reply['mime'] == job['mime'] &&
          (!job.containsKey('hasAudio') ||
              reply['hasAudio'] == job['hasAudio']);
    } on _Failure catch (failure) {
      if (_storageWaitReasons.contains(failure.code)) rethrow;
      if (failure.code == 'invalid_command') {
        throw const _Failure('worker_unavailable', 503);
      }
      if (const {
        'result_mismatch',
        'video_audio_changed',
        'video_aspect_changed',
        'video_color_changed',
        'invalid_media',
        'unsupported_media',
        'unsupported_jpeg',
        'unsupported_tracks',
        'unsupported_video',
        'unsupported_audio',
        'unsupported_hdr',
        'duration_limit',
        'image_limit',
        'file_limit',
      }.contains(failure.code)) {
        return false;
      }
      throw const _Failure('storage_error', 507);
    } on FormatException {
      throw const _Failure('storage_error', 507);
    }
  }

  Future<void> _recoverRetainedInputs() async {
    for (final job in _jobs.values.toList()) {
      if (_closed) return;
      final bytes = job['resultBytes'];
      final digest = job['resultSha256'];
      if (!_retainedInputs.containsKey(job['id']) ||
          (job['state'] != 'ready' && job['state'] != 'delivered') ||
          job['resultCleared'] == true ||
          bytes is! int ||
          digest is! String) {
        continue;
      }
      try {
        if (await _matchesStoredFile(job, _result(job), bytes, digest) &&
            !_closed &&
            identical(_jobs[job['id']], job)) {
          _discardInput(job);
          _managedFile(job, _resultCheckpoint(job))?.deleteSync();
        }
      } on FileSystemException {
        // A missing or inaccessible output cannot authorize input cleanup.
      }
    }
  }

  void _discardInput(Json job) {
    final id = job['id'] as String;
    try {
      _managedFile(job, _input(job))?.deleteSync();
      _retainedInputs.remove(id);
    } on FileSystemException {
      _retainedInputs[id] = job['bytes'] as int;
    }
  }

  void _finishResult(Json job, File verified, int bytes, String digest) {
    final destination = _result(job);
    if (verified.path != destination.path) {
      _managedResult(job);
      verified.renameSync(destination.path);
    }
    _record(job, {
      'state': 'ready',
      'resultBytes': bytes,
      'resultSha256': digest,
      'error': null,
    });
    _discardInput(job);
    _delete(_resultCheckpoint(job));
    if (_retainedInputs.containsKey(job['id'])) onChange?.call();
  }

  Json _public(Json job) => {
    ...job,
    if (_performanceProgress[job['id']] case final performance?)
      'performance': {
        ...performance,
        'ageMs':
            _performanceClock.elapsedMilliseconds -
            (performance['last'] as int),
      }..remove('last'),
    if (_verificationBytes[job['id']] case final transfers?)
      'verificationBytes': transfers.values.reduce(max),
    if (job['state'] == 'queued' || job['state'] == 'encoding')
      if (_unwrittenStorageWait[job['id']] case final code?) ...{
        'state': 'storage_wait',
        'error': code,
      },
  }..remove('owner');

  Future<Process> _startWorker(List<String> arguments) async {
    try {
      return await Process.start(worker, arguments);
    } on ProcessException {
      throw const _Failure('worker_unavailable', 503);
    }
  }

  Future<Json> _runWorker(List<String> arguments) async {
    final process = await _startWorker(arguments);
    return _workerReply(process, const Duration(minutes: 2));
  }

  Future<Json> _runJobWorker(String id, List<String> arguments) async {
    final profile = arguments.first == 'encode'
        ? await _performanceIdentity()
        : null;
    final observed = LiveProgress();
    if (arguments.first == 'encode') _performanceProgress.remove(id);
    final process = await _startWorker(arguments);
    _encoder = process;
    try {
      if (_closed || _jobs[id]!['state'] == 'cancelled') process.kill();
      return await _workerReply(
        process,
        const Duration(minutes: 2),
        onMemory: arguments.first == 'encode'
            ? (value) => _lastEncoderMemory = Map.unmodifiable(value)
            : null,
        onProgress: arguments.first != 'encode'
            ? null
            : (phase, completed, elapsedMs) {
                if (phase != 'video_encode' ||
                    completed < 0 ||
                    completed > 100000) {
                  return;
                }
                observed.add(completed / 100000, elapsedMs);
                final rate = observed.rate(elapsedMs);
                _performanceProgress[id] = {
                  'profile': ?profile,
                  'fraction': completed / 100000,
                  'last': _performanceClock.elapsedMilliseconds,
                  if (rate != null) 'codecMs': 1 / rate,
                };
                if (_performanceProgress.length > 128) {
                  _performanceProgress.remove(_performanceProgress.keys.first);
                }
              },
      );
    } finally {
      _encoder = null;
    }
  }

  Future<Json> _workerReply(
    Process process,
    Duration limit, {
    void Function(Map<String, int>)? onMemory,
    void Function(String phase, int completed, int elapsedMs)? onProgress,
  }) async {
    final output = utf8.decoder.bind(process.stdout).join();
    final elapsed = Stopwatch()..start();
    var lastAdvance = Duration.zero;
    String? previous;
    var stalled = false;
    final errors = utf8.decoder
        .bind(process.stderr)
        .transform(const LineSplitter())
        .forEach((line) {
          if (line.startsWith('SC_MEMORY ')) {
            try {
              final value = jsonDecode(line.substring(10));
              if (value is Map &&
                  value.values.every((item) => item is int && item >= 0)) {
                onMemory?.call(value.cast<String, int>());
              }
            } on FormatException {
              /* An invalid diagnostic is not media proof. */
            }
          }
          if (RegExp(r'^SC_PROGRESS [a-z_]+ [0-9]+$').hasMatch(line) &&
              line != previous) {
            previous = line;
            lastAdvance = elapsed.elapsed;
            final parts = line.split(' ');
            onProgress?.call(
              parts[1],
              int.parse(parts[2]),
              elapsed.elapsedMilliseconds,
            );
          }
        });
    // No total encode deadline: only actual byte/frame/phase advancement extends
    // this watchdog. Repeated heartbeat lines do not count as progress.
    final timeout = Timer.periodic(const Duration(seconds: 1), (_) {
      if (elapsed.elapsed - lastAdvance >= limit) {
        stalled = true;
        process.kill();
      }
    });
    try {
      final status = await process.exitCode;
      final reply = await output;
      await errors;
      if (stalled) throw const _Failure('worker_stalled');
      if (reply.isEmpty) throw const _Failure('worker_stopped');
      final data = jsonDecode(reply);
      if (data is! Json) throw const _Failure('worker_failed');
      if (status != 0) {
        final error = data['error'];
        throw _Failure(error is String ? error : 'worker_failed');
      }
      return data;
    } finally {
      timeout.cancel();
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      await _route(request);
    } on _Failure catch (error) {
      _send(response, {'error': error.code}, error.status);
    } on FormatException {
      _send(response, {'error': 'invalid_request'}, 400);
    } on TimeoutException {
      _send(response, {'error': 'transfer_timeout'}, 408);
    } on FileSystemException catch (error) {
      _send(response, {'error': storageFailureCode(error)}, 507);
    } catch (_) {
      _send(response, {'error': 'request_failed'}, 500);
    } finally {
      try {
        await response.close();
      } on IOException {
        // A disconnect leaves all committed records intact.
      }
    }
  }

  Future<void> _route(HttpRequest request) async {
    final parts = request.uri.pathSegments;
    final method = request.method;
    final response = request.response;
    if (parts.length == 2 &&
        parts[0] == 'v1' &&
        parts[1] == 'pair' &&
        method == 'POST') {
      final body = await _body(request);
      final code = body['code'];
      final token = body['token'];
      if (_peer != null ||
          _invitationHash == null ||
          _failedPairs >= 5 ||
          _invitationAge.elapsed >= const Duration(minutes: 5)) {
        throw const _Failure('pairing_closed', 403);
      }
      final peer = token is String && _token.hasMatch(token)
          ? Sha256.of(ascii.encode(token))
          : null;
      if (code is! String ||
          !_token.hasMatch(code) ||
          peer == null ||
          _usedPeerHashes.contains(peer) ||
          token == code ||
          !_equal(_invitationHash!, Sha256.of(ascii.encode(code)))) {
        _failedPairs++;
        throw const _Failure('pairing_code', 403);
      }
      final name = body['phoneName'];
      if (name != null && !isDeviceName(name)) {
        throw const _Failure('invalid_device_name', 400);
      }
      final phoneName = readDeviceName(name, 'Телефон');
      _append({'peer': peer, 'phoneName': phoneName});
      _usedPeerHashes.add(peer);
      _peer = peer;
      _phoneName = phoneName;
      _invitationHash = null;
      _invitationAge.stop();
      onChange?.call();
      _send(response, {'version': companionProtocolVersion}, 201);
      return;
    }

    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    final token = auth?.startsWith('Bearer ') == true ? auth!.substring(7) : '';
    final peer = _peer;
    if (peer == null ||
        !_token.hasMatch(token) ||
        !_equal(peer, Sha256.of(ascii.encode(token)))) {
      throw const _Failure('unauthorized', 401);
    }
    if (parts.length == 2 &&
        parts[0] == 'v1' &&
        parts[1] == 'capabilities' &&
        method == 'GET') {
      final space = await _runWorker(['space', root.path]);
      final codecs = await _runWorker(['capabilities']);
      final performanceProfile = await _performanceIdentity();
      if (_peer != peer) throw const _Failure('unauthorized', 401);
      _send(response, {
        'version': companionProtocolVersion,
        'performanceProfile': ?performanceProfile,
        'media': [
          if (codecs['jpeg'] == true) 'image/jpeg',
          if (codecs['h264'] == true) 'video/mp4',
        ],
        'profiles': ['quality', 'compact'],
        'photoMetadata': ['strip'],
        'videoTargetKbps': true,
        'aac': codecs['aac'] == true,
        'inputVideoCodecs': [if (codecs['h264'] == true) 'video/avc'],
        'inputAudioCodecs': [if (codecs['aac'] == true) 'audio/mp4a-latm'],
        'maxBytes': companionMaxFileBytes,
        'outputReserveBytes': mediaOutputReserve,
        'available': space['available'],
        'reserveBytes': _limits.reserveBytes,
        if (_limits.quotaBytes > 0)
          'quotaAvailable': max(0, _limits.quotaBytes - reservedBytes),
      });
      return;
    }
    if (parts.length < 3 ||
        parts[0] != 'v1' ||
        parts[1] != 'jobs' ||
        !_id.hasMatch(parts[2]) ||
        parts.length > 4) {
      throw const _Failure('unknown_route', 404);
    }
    final id = parts[2];
    final action = parts.length == 4 ? parts[3] : '';
    if (action.isEmpty && method == 'PUT') {
      await _prepare(id, peer, request);
      return;
    }
    final job = _jobs[id];
    if (job == null && action == 'cancel' && method == 'PUT') {
      if (visibleJobs.length >= 2048) {
        throw const _Failure('companion_quota', 507);
      }
      // Reserve this identity so an in-flight manifest cannot resurrect it.
      _send(
        response,
        _public(
          _record(
            {'id': id, 'owner': peer, 'bytes': 0},
            {'state': 'cancelled'},
          ),
        ),
      );
      return;
    }
    if (job == null || job['owner'] != peer) {
      throw const _Failure('unknown_job', 404);
    }
    if (action.isEmpty && method == 'GET') {
      _send(response, _public(job));
    } else if (action == 'input' && method == 'PUT') {
      await _receive(job, request);
    } else if (action == 'result' && method == 'GET') {
      if (job['state'] != 'ready' && job['state'] != 'delivered') {
        throw const _Failure('result_unavailable');
      }
      if (job['resultCleared'] == true) {
        throw const _Failure('result_cleared', 410);
      }
      await _serveResult(job, request);
    } else if (action == 'receipt' && method == 'PUT') {
      final receipt = await _body(request);
      final latest = _jobs[id]!;
      final publication = receipt['publication'];
      if (_peer != peer) throw const _Failure('unauthorized', 401);
      final resultBytes = latest['resultBytes'];
      final resultHash = latest['resultSha256'];
      final cancelledResult =
          latest['state'] == 'cancelled' &&
          resultBytes is int &&
          resultBytes > 0 &&
          resultBytes <= companionMaxFileBytes &&
          resultHash is String &&
          _digest.hasMatch(resultHash);
      if ((latest['state'] != 'ready' &&
              latest['state'] != 'delivered' &&
              !cancelledResult) ||
          receipt['sha256'] != latest['resultSha256'] ||
          receipt['bytes'] != latest['resultBytes'] ||
          receipt['item'] != latest['item'] ||
          receipt['attempt'] != latest['attempt'] ||
          publication is! String ||
          !_id.hasMatch(publication) ||
          (latest['publication'] != null &&
              latest['publication'] != publication)) {
        throw const _Failure('receipt_mismatch');
      }
      final delivered = latest['state'] == 'delivered'
          ? latest
          : _record(latest, {
              'state': 'delivered',
              'publication': publication,
              'deliveredAt': DateTime.now().toUtc().millisecondsSinceEpoch,
              if (cancelledResult) 'resultCleared': true,
            });
      _send(response, _public(delivered));
    } else if (action == 'cancel' && method == 'PUT') {
      if (job['state'] == 'delivered') {
        throw const _Failure('already_delivered');
      }
      _send(response, _public(await _cancelJob(job)));
    } else {
      throw const _Failure('unknown_route', 404);
    }
  }

  Future<Json> _cancelJob(Json job) async {
    final id = job['id'] as String;
    if (job['state'] != 'cancelled') _record(job, {'state': 'cancelled'});
    _unwrittenStorageWait.remove(id);
    if (_active == id) _encoder?.kill();
    final upload = _receiving[id];
    final readers = _returning.remove(id);
    try {
      if (upload != null) {
        try {
          await upload.reader.cancel();
        } finally {
          await upload.finished;
        }
      }
      if (readers != null) {
        await Future.wait(readers.toList().map((reader) => reader.cancel()));
      }
    } on IOException {
      // The cancellation is already durable. Reconcile any retained file.
    } finally {
      _discardInput(job);
      _discardManagedFile(job, _partial(job));
      _discardManagedFile(job, _result(job));
      onChange?.call();
    }
    return _jobs[id]!;
  }

  Future<void> _prepare(String id, String peer, HttpRequest request) async {
    final body = await _body(request);
    final bytes = body['bytes'];
    final hash = body['sha256'];
    final item = body['item'];
    final attempt = body['attempt'];
    final mime = body['mime'];
    final profile = body['profile'];
    final hasAudio = body['hasAudio'];
    final displayName = body['displayName'];
    final modified = body['sourceModified'];
    final targetKbps = body['videoTargetKbps'];
    if (bytes is! int ||
        bytes < 1 ||
        hash is! String ||
        !_digest.hasMatch(hash) ||
        item is! String ||
        !_id.hasMatch(item) ||
        attempt is! String ||
        !_id.hasMatch(attempt) ||
        (attempt != id && !_jobs.containsKey(id)) ||
        (mime != 'image/jpeg' && mime != 'video/mp4') ||
        profile is! String ||
        (hasAudio != null && (mime != 'video/mp4' || hasAudio is! bool)) ||
        body['keepPhotoMetadata'] != false ||
        (targetKbps != null &&
            (mime != 'video/mp4' ||
                targetKbps is! int ||
                targetKbps < 100 ||
                targetKbps > 32000)) ||
        (displayName != null &&
            (displayName is! String ||
                displayName.runes.length > 255 ||
                RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
                    .hasMatch(displayName))) ||
        (modified != null &&
            (modified is! int || modified < 0 || modified > 253402300799))) {
      throw const _Failure('invalid_manifest', 422);
    }
    if (bytes > companionMaxFileBytes) {
      throw const _Failure('file_limit', 422);
    }
    if (profile != 'quality' && profile != 'compact') {
      throw const _Failure('unsupported_profile', 422);
    }
    final manifest = {
      'id': id,
      'owner': peer,
      'item': item,
      'attempt': attempt,
      'mime': mime,
      'profile': profile,
      'bytes': bytes,
      'sha256': hash,
      'hasAudio': ?hasAudio,
      'displayName': ?displayName,
      'sourceModified': ?modified,
      'videoTargetKbps': ?targetKbps,
    };
    final space = await _runWorker(['space', root.path]);
    final codecs = _jobs[id] == null
        ? await _runWorker(['capabilities'])
        : null;
    if (_peer != peer) throw const _Failure('unauthorized', 401);
    final previous = _jobs[id];
    if (previous != null) {
      if (previous['owner'] == peer &&
          previous['state'] == 'cancelled' &&
          previous['bytes'] == 0) {
        _send(request.response, _public(previous));
        return;
      }
      if ((previous.containsKey('hasAudio') &&
              previous['hasAudio'] != hasAudio) ||
          manifest.entries.any(
            (entry) =>
                !const [
                  'hasAudio',
                  'displayName',
                  'sourceModified',
                ].contains(entry.key) &&
                previous[entry.key] != entry.value,
          )) {
        throw const _Failure('manifest_conflict');
      }
      if (previous['state'] == 'awaiting_input') {
        final recovered = await _recoverUpload(previous);
        if (_peer != peer) throw const _Failure('unauthorized', 401);
        if (recovered['state'] == 'queued') _schedule();
        _send(request.response, _public(recovered));
      } else if (previous['state'] == 'storage_wait' ||
          _unwrittenStorageWait.containsKey(id)) {
        final queued = _record(previous, {'state': 'queued', 'error': null});
        _unwrittenStorageWait.remove(id);
        _schedule();
        _send(request.response, _public(queued));
      } else {
        _send(request.response, _public(previous));
      }
      return;
    }
    if (!_acceptingNew) throw const _Failure('new_jobs_paused', 503);
    if (mime == 'image/jpeg'
        ? codecs!['jpeg'] != true
        : codecs!['h264'] != true ||
              (hasAudio != false && codecs['aac'] != true)) {
      throw const _Failure('codec_unavailable', 422);
    }
    if (visibleJobs.length >= 2048 ||
        (_limits.quotaBytes > 0 &&
            addMediaBytes(
                  reservedBytes,
                  addMediaBytes(bytes, mediaOutputBudget(bytes)),
                ) >
                _limits.quotaBytes)) {
      throw const _Failure('companion_quota', 507);
    }
    final available = space['available'] as int;
    if (bytes > available ||
        mediaOutputBudget(bytes) > available - bytes ||
        _limits.reserveBytes > available - bytes - mediaOutputBudget(bytes)) {
      throw const _Failure('no_space', 507);
    }
    _folder(manifest).createSync();
    final saved = _record(manifest, {'state': 'awaiting_input'});
    _send(request.response, _public(saved), 201);
  }

  Future<void> _receive(Json job, HttpRequest request) async {
    if (job['state'] != 'awaiting_input') {
      throw const _Failure('input_already_committed');
    }
    final expected = job['bytes'] as int;
    final id = job['id'] as String;
    if (request.contentLength != expected) {
      throw const _Failure('length_mismatch', 422);
    }
    if (_receiving.containsKey(id)) throw const _Failure('transfer_active');
    final reader = StreamIterator(request.timeout(_idle));
    final finished = Completer<void>();
    _receiving[id] = (reader: reader, finished: finished.future);
    final partial = _partial(job);
    try {
      onChange?.call();
      final file = await partial.open(mode: FileMode.write);
      final hash = Sha256();
      var received = 0;
      try {
        while (await reader.moveNext()) {
          if (_jobs[id]!['state'] == 'cancelled') {
            throw const _Failure('job_cancelled');
          }
          final chunk = reader.current;
          received += chunk.length;
          if (received > expected) throw const _Failure('length_mismatch', 422);
          hash.add(chunk);
          await file.writeFrom(chunk);
        }
        if (_jobs[id]!['state'] == 'cancelled') {
          throw const _Failure('job_cancelled');
        }
        if (received != expected ||
            !_equal(hash.close(), job['sha256'] as String)) {
          throw const _Failure('input_mismatch', 422);
        }
        await file.flush();
      } finally {
        await file.close();
      }
      if (_peer != job['owner']) throw const _Failure('unauthorized', 401);
      if (_jobs[id]!['state'] == 'cancelled') {
        throw const _Failure('job_cancelled');
      }
      final committed = _input(job);
      partial.renameSync(committed.path);
      final queued = _record(job, {'state': 'queued'});
      _schedule();
      _send(request.response, _public(queued), 201);
    } finally {
      try {
        await reader.cancel();
      } finally {
        _discardManagedFile(job, partial);
        _receiving.remove(id);
        finished.complete();
        onChange?.call();
      }
    }
  }

  void _schedule() {
    if (_closed || _draining != null) return;
    _draining = _drain().whenComplete(() => _draining = null);
  }

  Future<void> _drain() async {
    while (!_closed) {
      final jobs = _jobs.values.where(
        (job) =>
            !_unwrittenStorageWait.containsKey(job['id']) &&
            (job['state'] == 'queued' || job['state'] == 'encoding'),
      );
      if (jobs.isEmpty) return;
      final job = jobs.first;
      final id = job['id'] as String;
      final input = _input(job);
      final partial = File(
        '${_folder(job).path}/${_secret()}.${_extension(job)}',
      );
      _active = id;
      var checkpointed = false;
      try {
        if (await _recoverPreparedResult(job) ||
            _closed ||
            _jobs[id]!['state'] == 'cancelled') {
          continue;
        }
        _record(job, {'state': 'encoding'});
        if (!await input.exists() ||
            await input.length() != job['bytes'] ||
            !_equal(await _fileDigest(input), job['sha256'] as String)) {
          throw const _Failure('input_missing');
        }
        if (_closed || _jobs[id]!['state'] == 'cancelled') continue;
        final info = await _runWorker(['inspect', input.path]);
        if (info['mime'] != job['mime'] ||
            (job.containsKey('hasAudio') &&
                info['hasAudio'] != job['hasAudio'])) {
          throw const _Failure('type_mismatch');
        }
        if (_closed || _jobs[id]!['state'] == 'cancelled') continue;
        final disk = await _runWorker(['space', root.path]);
        final free = disk['available'] as int;
        final outputBudget = mediaOutputBudget(job['bytes'] as int);
        if (outputBudget > free || _limits.reserveBytes > free - outputBudget) {
          throw const _Failure('no_space', 507);
        }
        final result = await _runJobWorker(id, [
          'encode',
          input.path,
          partial.path,
          job['profile'] as String,
          if (job['videoTargetKbps'] case final int target) '$target',
        ]);
        final bytes = await partial.length();
        if (bytes < 1 ||
            bytes > companionMaxFileBytes ||
            result['bytes'] != bytes ||
            result['mime'] != job['mime']) {
          throw const _Failure('invalid_result');
        }
        final hash = await _fileDigest(partial);
        final file = await partial.open(mode: FileMode.append);
        try {
          await file.flush();
        } finally {
          await file.close();
        }
        if (_closed || _jobs[id]!['state'] == 'cancelled') continue;
        _resultCheckpoint(job).writeAsStringSync(
          jsonEncode({
            'file': partial.uri.pathSegments.last,
            'bytes': bytes,
            'sha256': hash,
          }),
          flush: true,
        );
        checkpointed = true;
        _finishResult(job, partial, bytes, hash);
      } catch (error) {
        if (!_closed && _jobs[id]!['state'] != 'cancelled') {
          final reason = switch (error) {
            _Failure(:final code) => code,
            FileSystemException() => storageFailureCode(error),
            _ => 'worker_failed',
          };
          final wait = _storageWaitReasons.contains(reason);
          try {
            _record(job, {
              'state': wait ? 'storage_wait' : 'failed',
              'error': reason,
            });
          } on FileSystemException catch (failure) {
            // A full or missing journal volume must not discard the committed input.
            _unwrittenStorageWait[id] = storageFailureCode(failure);
            onChange?.call();
            return;
          }
          if (!wait) _discardInput(job);
        }
      } finally {
        _encoder = null;
        _active = null;
        final cancelled = _jobs[id]!['state'] == 'cancelled';
        if (!checkpointed || cancelled) _delete(partial);
        if (cancelled) {
          _delete(_resultCheckpoint(job));
          _discardInput(job);
          _delete(_result(job));
        }
      }
    }
  }

  Future<void> _serveResult(Json job, HttpRequest request) async {
    final id = job['id'] as String;
    final response = request.response;
    final verify = request.uri.queryParameters['verify'] == '1';
    final reader = StreamIterator(_openResult(job, verify));
    final readers = _returning.putIfAbsent(id, () => {});
    readers.add(reader);
    try {
      onChange?.call();
      if (!await reader.moveNext() || _jobs[id]!['state'] == 'cancelled') {
        throw const _Failure('result_unavailable');
      }
      response.contentLength = job['resultBytes'] as int;
      response.headers.contentType = ContentType.parse(job['mime'] as String);
      try {
        await response.addStream(_streamReturn(id, reader));
      } on IOException {
        // A disconnect leaves a non-cancelled result available for a new request.
      }
    } finally {
      try {
        await reader.cancel();
      } finally {
        readers.remove(reader);
        if (readers.isEmpty) _returning.remove(id);
        onChange?.call();
      }
    }
  }

  Stream<List<int>> _streamReturn(
    String id,
    StreamIterator<List<int>> reader,
  ) async* {
    do {
      if (_jobs[id]!['state'] == 'cancelled') return;
      yield reader.current;
    } while (await reader.moveNext());
  }

  Stream<List<int>> _openResult(Json job, bool verify) async* {
    final id = job['id'] as String;
    final result = _managedResult(job);
    if (result == null) {
      if (!root.existsSync()) throw const _Failure('storage_error', 507);
      throw const _Failure('result_missing', 410);
    }
    final file = await result.open();
    final transfer = Object();
    Map<Object, int>? verification;
    try {
      final length = await file.length();
      if (length != job['resultBytes']) {
        throw _Failure(verify ? 'result_corrupt' : 'result_missing', 410);
      }
      if (verify) {
        final hash = Sha256();
        verification = _verificationBytes.putIfAbsent(id, () => {});
        verification[transfer] = 0;
        var checked = 0;
        await for (final chunk in _readResult(id, file, length)) {
          hash.add(chunk);
          checked += chunk.length;
          verification[transfer] = checked;
        }
        if (_jobs[id]!['state'] == 'cancelled') return;
        if (!_equal(hash.close(), job['resultSha256'] as String)) {
          throw const _Failure('result_corrupt', 410);
        }
        await file.setPosition(0);
      }
      yield* _readResult(id, file, length);
    } finally {
      verification?.remove(transfer);
      if (verification?.isEmpty == true) _verificationBytes.remove(id);
      await file.close();
    }
  }

  void _discardManagedFile(Json job, File file) {
    try {
      _managedFile(job, file)?.deleteSync();
    } on FileSystemException {
      // Keep charging the retained copy until a retry can remove it.
    }
  }

  Stream<List<int>> _readResult(
    String id,
    RandomAccessFile file,
    int length,
  ) async* {
    var remaining = length;
    while (remaining > 0 && _jobs[id]!['state'] != 'cancelled') {
      final chunk = await file.read(min(64 * 1024, remaining));
      if (chunk.isEmpty || _jobs[id]!['state'] == 'cancelled') return;
      remaining -= chunk.length;
      yield chunk;
    }
  }

  static void _delete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // A later cleanup can remove a closed temporary file.
    }
  }

  static Future<Json> _body(HttpRequest request) async {
    if (request.contentLength < 2 || request.contentLength > 4096) {
      throw const _Failure('invalid_body_length', 400);
    }
    final bytes = <int>[];
    await for (final chunk in request.timeout(_idle)) {
      bytes.addAll(chunk);
      if (bytes.length > 4096) throw const _Failure('invalid_body_length', 400);
    }
    final body = jsonDecode(utf8.decode(bytes));
    if (body is! Json) throw const FormatException('Expected object');
    return body;
  }

  static void _send(HttpResponse response, Json data, [int status = 200]) {
    try {
      response.statusCode = status;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(data));
    } on StateError {
      // Headers may already have been sent when a streaming peer dropped.
    }
  }
}
