import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'companion_client.dart';
import 'job_history.dart';
import 'gallery_destination.dart';
import 'media_facts.dart';
import 'selection_thumbnails.dart';
import 'sha256.dart';
import 'catalog_selection.dart';
import 'storage_failure.dart';

enum LocalPhase {
  checking,
  ready,
  queued,
  encoding,
  sending,
  onComputer,
  receiving,
  waiting,
  cancelPending,
  review,
  publishing,
  saved,
  skipped,
  failed,
  cancelled,
}

class LocalItem {
  const LocalItem(this.data);

  final Map<String, Object?> data;

  String get id => data['id']! as String;
  String get uri => data['uri']! as String;
  String get name => data['name']! as String;
  LocalPhase get phase => LocalPhase.values.byName(data['phase']! as String);
  int? get sourceBytes => data['sourceBytes'] as int?;
  String? get sourceSha256 => data['sourceSha256'] as String?;
  int? get outputBytes => data['outputBytes'] as int?;
  String? get error => data['error'] as String?;
  String? get attempt => data['attempt'] as String?;
  String? get savedUri => data['savedUri'] as String?;
  String? get savedName => data['savedName'] as String?;
  String? get location => data['location'] as String?;
  String? get mime => data['mime'] as String?;
  GalleryDestination get destination {
    if (data.containsKey('destination') && data['destination'] == null) {
      throw const FormatException('Invalid stored destination');
    }
    return GalleryDestination.fromJson(data['destination'], mime: mime!);
  }

  Map<String, Object?>? get destinationChange {
    final raw = data['destinationChange'];
    if (raw == null) return null;
    if (raw is! Map ||
        raw['destination'] is! Map ||
        raw['operation'] is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(raw['operation'] as String)) {
      throw const FormatException('Invalid destination change');
    }
    GalleryDestination.fromJson(raw['destination'], mime: mime!);
    return raw.cast<String, Object?>();
  }

  bool get recoverablePublication =>
      attempt != null &&
      (mime == 'image/jpeg' || mime == 'video/mp4') &&
      data['resultSha256'] is String &&
      (phase == LocalPhase.publishing ||
          (phase == LocalPhase.failed && data['failedAt'] == 'publishing'));
  bool get canChangeDestination =>
      recoverablePublication &&
      destinationChange == null &&
      data['publicationInvalid'] != true;

  MediaFacts? get sourceMedia {
    final facts = MediaFacts.stored(data['sourceMedia']);
    return facts?.mime == mime ? facts : null;
  }

  MediaFacts? get outputMedia {
    final facts = MediaFacts.stored(data['outputMedia']);
    return facts?.mime == mime ? facts : null;
  }

  bool get compact => data['compact'] == true;
  bool get keepPhotoMetadata => data['keepPhotoMetadata'] == true;
  int? get width => data['width'] as int?;
  int? get height => data['height'] as int?;
  bool get hasAudio => data['hasAudio'] == true;
  bool get hasDate => data['outputHasDate'] == true;
  bool get hasLocation => data['outputHasLocation'] == true;
  String? get peerKey => data['peerKey'] as String?;
  bool get remote => peerKey != null;
  bool get receiptPending => data['receiptPending'] == true;
  bool get remoteReady => data['remoteReady'] == true;
  String? get originalState => data['originalState'] as String?;
  bool get canReviewOriginal =>
      phase == LocalPhase.saved &&
      savedUri != null &&
      data['sourceSha256'] is String &&
      data['resultSha256'] is String &&
      originalState != 'trashed' &&
      originalState != 'pending' &&
      originalState != 'uncertain';

  Map<String, Object?> get originalRequest => {
    'id': id,
    'operation': data['trashOperation'],
    'source': uri,
    'target': data['trashSource'],
    'sourceHash': data['sourceSha256'],
    'copy': savedUri,
    'copyHash': data['resultSha256'],
  };

  bool get interrupted => switch (phase) {
    LocalPhase.checking ||
    LocalPhase.queued ||
    LocalPhase.encoding ||
    LocalPhase.sending ||
    LocalPhase.onComputer ||
    LocalPhase.receiving ||
    LocalPhase.waiting ||
    LocalPhase.cancelPending ||
    LocalPhase.publishing => true,
    _ => false,
  };

  bool get canRelease => switch (phase) {
    LocalPhase.saved =>
      originalState != 'pending' && originalState != 'uncertain',
    LocalPhase.skipped || LocalPhase.cancelled => true,
    _ => false,
  };

  bool get canHideFromHistory => switch (phase) {
    LocalPhase.saved =>
      !receiptPending &&
          originalState != 'pending' &&
          originalState != 'uncertain',
    LocalPhase.skipped || LocalPhase.cancelled || LocalPhase.failed => true,
    _ => false,
  };

  bool get _failedSelection =>
      phase == LocalPhase.failed &&
      data['failedAt'] == 'checking' &&
      sourceSha256 == null &&
      attempt == null;

  bool get canExclude => phase == LocalPhase.ready || _failedSelection;

  bool get excludedFromSelection =>
      phase == LocalPhase.skipped && attempt == null;

  LocalItem _excludeFromSelection() => transition(LocalPhase.skipped, {
    'error': error,
    'errorCode': data['errorCode'],
  });

  bool get needsSourceSelection {
    if (phase != LocalPhase.failed) return false;
    final code = data['errorCode'];
    return data['sourceSelectionRequired'] == true ||
        code == 'source_changed' ||
        (data['failedAt'] == 'checking' &&
            (code == 'access' || code == 'source_missing')) ||
        (_failedSelection &&
            const {
              'invalid_media',
              'unsupported_media',
              'file_limit',
            }.contains(code));
  }

  bool get canCancelItem =>
      interrupted &&
      phase != LocalPhase.publishing &&
      phase != LocalPhase.cancelPending;

  LocalItem transition(
    LocalPhase phase, [
    Map<String, Object?> fields = const {},
  ]) {
    return LocalItem({
      ...data,
      'phase': phase.name,
      'error': null,
      'errorCode': null,
      ...fields,
    });
  }
}

/// Durable local queue. Only one file operation is dispatched to the platform
/// at a time. The platform owns temporary media and idempotent publication.
class LocalJobs extends ChangeNotifier {
  LocalJobs() {
    _progressSubscription = _events.receiveBroadcastStream().listen((event) {
      if (event is! Map) return;
      if (event['workInterrupted'] case final String reason) {
        if (!_foregroundActive || _backgroundPaused) return;
        final code = reason == 'background_timeout'
            ? reason
            : 'background_stopped';
        _backgroundReason = code;
        _connection?.close();
        error = _backgroundMessage(code);
        _notify();
      } else if (event['id'] == _active?.attempt) {
        progress = (event['progress'] as num?)?.toDouble();
        _notify();
      }
    }, onError: (Object _) {});
  }

  static const _channel = MethodChannel('smartcompressor/media');
  static const _events = EventChannel('smartcompressor/media/progress');
  static final _random = Random.secure();
  static const _publicationValidationRevision = 2;

  final thumbnails = SelectionThumbnails();
  final _items = <String, LocalItem>{};
  final _hiddenHistory = <String>{};
  late final StreamSubscription<Object?> _progressSubscription;
  static const _journalMismatch =
      'Журнал заданий отсутствует или изменился. Восстановите его и откройте приложение снова.';

  File? _journal;
  int _journalLength = 0;
  List<int> _lastRecord = const [];
  Future<void> _journalTail = Future.value();
  LocalItem? _active;
  Future<List<LocalItem>>? _cancelIntent;
  bool _stopRequested = false;
  bool _foregroundActive = false;
  String? _backgroundReason;
  bool get _backgroundPaused => _backgroundReason != null;
  bool _disposed = false;
  CompanionPeer? _peer;
  CompanionPeer? _pendingPeer;
  CompanionClient? _connection;

  bool busy = false;
  double? progress;
  String? error;
  List<LocalItem> get items => List.unmodifiable(_items.values);
  List<LocalItem> get visibleItems =>
      _items.values.where((item) => !_hiddenHistory.contains(item.id)).toList();
  String? get activeId => _active?.id;
  bool get _shouldStop => _stopRequested || _backgroundPaused || _disposed;
  bool get canCancel =>
      !_shouldStop &&
      (_active?.canCancelItem == true ||
          _active?.phase == LocalPhase.publishing);
  CompanionPeer? get trustedComputer => _peer ?? _pendingPeer;
  String? get computer => _peer?.address.authority;
  String? get pendingComputer => _pendingPeer?.address.authority;
  bool get canReadHistory => _journal != null;
  bool get needsResume =>
      items.any((item) => item.interrupted || item.receiptPending);

  Future<bool?> configureNotifications() =>
      _channel.invokeMethod<bool>('configureNotifications');

  Future<void> initialize() => _perform(() async {
    _journal = null;
    final root = (await _channel.invokeMethod<String>('storageRoot'))!;
    final file = File('$root/jobs.jsonl');
    await file.parent.create(recursive: true);
    final restored = <String, LocalItem>{};
    final hidden = <String>{};
    final bytes = await file.exists() ? await file.readAsBytes() : <int>[];
    final validLength = bytes.lastIndexOf(10) + 1;
    final records = const LineSplitter().convert(
      utf8.decode(bytes.sublist(0, validLength)),
    );
    for (final record in records) {
      final data = (jsonDecode(record) as Map).cast<String, Object?>();
      if (data.containsKey('hiddenHistory')) {
        hidden.addAll(historyIds(data['hiddenHistory']));
        continue;
      }
      for (final row in androidJournalItems(data)) {
        final item = LocalItem(row);
        item.phase; // Validate before any state becomes visible.
        item.destinationChange;
        restored[item.id] = item;
      }
    }
    final workspace = Directory('$root/media');
    if (await workspace.exists()) {
      await for (final entry in workspace.list(followLinks: false)) {
        if (entry is Directory &&
            !restored.containsKey(
              entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty),
            ) &&
            !await entry.list(followLinks: false).isEmpty) {
          throw StateError(_journalMismatch);
        }
      }
    }
    if (validLength != bytes.length) {
      final output = await file.open(mode: FileMode.append);
      try {
        if (await output.length() != bytes.length) {
          throw StateError(_journalMismatch);
        }
        await output.truncate(validLength);
        await output.flush();
      } finally {
        await output.close();
      }
    }
    _journalLength = validLength;
    _lastRecord = validLength > 1
        ? bytes.sublist(bytes.lastIndexOf(10, validLength - 2) + 1, validLength)
        : bytes.sublist(0, validLength);
    _items
      ..clear()
      ..addAll(restored);
    _hiddenHistory
      ..clear()
      ..addAll(hidden);
    _journal = file;
    for (final item in restored.values.where((item) => item.canRelease)) {
      await _release(item);
    }
    for (final item in restored.values.where(
      (item) => item.phase == LocalPhase.cancelPending && !item.remote,
    )) {
      await _record(item.transition(LocalPhase.cancelled));
    }
    final interruptedTrash = items
        .where((item) => item.originalState == 'pending')
        .toList();
    for (var i = 0; i < interruptedTrash.length; i += 20) {
      await _finishTrash(
        'reconcileTrash',
        interruptedTrash.skip(i).take(20).toList(),
      );
    }
    try {
      final savedPeer = await _channel.invokeMethod<String>('readPeer');
      if (savedPeer != null) {
        final data = jsonDecode(savedPeer);
        if (data is! Map<String, dynamic> ||
            data['address'] is! String ||
            data['pin'] is! String ||
            data['token'] is! String) {
          throw const FormatException('Invalid stored companion credentials');
        }
        final peer = CompanionPeer.fromJson(data);
        if (data['pending'] == true) {
          _pendingPeer = peer;
        } else {
          _peer = peer;
        }
      }
    } on PlatformException {
      error = _peerReadError;
    } on FormatException {
      error = _peerReadError;
    }
  });

  Future<Uint8List?> refreshSelectionThumbnail(LocalItem item) async {
    if (busy || _disposed || item.sourceSha256 == null || item.canRelease) {
      return null;
    }
    final current = _items[item.id];
    if (current?.sourceSha256 != item.sourceSha256) return null;
    busy = true;
    _notify();
    try {
      return await _channel.invokeMethod<Uint8List>(
        'refreshSelectionThumbnail',
        {'id': item.id, 'sourceSha256': item.sourceSha256},
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } finally {
      busy = false;
      _notify();
    }
  }

  int get cleanableTemporaryJobs =>
      items.where((item) => item.canRelease).length;

  Future<({int cleared, int failed})?> cleanCompletedTemporaryFiles() async {
    ({int cleared, int failed})? result;
    await _perform(() async {
      _requireJournal();
      await _journalTail;
      final eligible = items.where((item) => item.canRelease).toList();
      if (eligible.isEmpty) {
        result = (cleared: 0, failed: 0);
        return;
      }
      final visible = await _journal!.open();
      try {
        if (!await _matchesJournal(visible, _journalLength, _lastRecord)) {
          _invalidateJournal();
        }
        await visible.setPosition(0);
        final bytes = await visible.read(_journalLength);
        final latest = <String, Map<String, Object?>>{};
        for (final line in const LineSplitter().convert(utf8.decode(bytes))) {
          final entry = (jsonDecode(line) as Map).cast<String, Object?>();
          if (entry.containsKey('hiddenHistory')) continue;
          for (final row in androidJournalItems(entry)) {
            latest[row['id']! as String] = row;
          }
        }
        for (final item in eligible) {
          if (jsonEncode(latest[item.id]) != jsonEncode(item.data)) {
            _invalidateJournal();
          }
        }
      } finally {
        await visible.close();
      }
      var cleared = 0;
      var failed = 0;
      for (final item in eligible) {
        try {
          await _channel.invokeMethod<void>('release', {'id': item.id});
          thumbnails.dropIds({item.id});
          cleared++;
        } on PlatformException {
          failed++;
        }
      }
      result = (cleared: cleared, failed: failed);
    });
    return result;
  }

  Future<void> clearHistory(Set<String> confirmed) => _perform(() async {
    final ids = visibleItems
        .where((item) => item.canHideFromHistory && confirmed.contains(item.id))
        .map((item) => item.id)
        .toList();
    if (ids.isEmpty) return;
    await _journalTail;
    await _appendJournal('${jsonEncode({'hiddenHistory': ids})}\n');
    _hiddenHistory.addAll(ids);
    thumbnails.dropIds(ids.toSet());
  });

  Future<DiagnosticReport?> diagnosticReport() async {
    await _journalTail;
    final file = _journal;
    if (file == null || _disposed) return null;
    final expected = _journalLength;
    final lastRecord = _lastRecord;
    try {
      final bytes = await file.exists() ? await file.readAsBytes() : <int>[];
      // An active job can append while the report reads the journal.
      final complete = bytes.lastIndexOf(10) + 1;
      if (complete < expected ||
          !listEquals(
            bytes.sublist(expected - lastRecord.length, expected),
            lastRecord,
          )) {
        throw StateError(_journalMismatch);
      }
      return DiagnosticReport.fromJournal(
        const LineSplitter().convert(utf8.decode(bytes.sublist(0, complete))),
        companion: false,
        hidden: _hiddenHistory,
      );
    } on Object {
      error = 'Журнал заданий недоступен. Повторите попытку.';
      _notify();
      return null;
    }
  }

  Future<void> pairComputer(String text, {String phoneName = 'Телефон'}) =>
      _perform(() async {
        try {
          if (_peer != null) {
            throw StateError('Сначала уберите сохранённое сопряжение');
          }
          if (_pendingPeer != null) {
            throw StateError('Сначала сверьте незавершённое сопряжение');
          }
          final invite = CompanionInvitation.parse(text);
          final peer = invite.peer.withPhoneName(phoneName);
          // Retain the credential before the companion can commit it.
          await _savePeer(peer, pending: true);
          final client = CompanionClient(peer);
          try {
            try {
              await client.pair(invite.code);
            } on IOException {
              // The peer can already have committed the credential if its reply was lost.
              await client.capabilities();
            } on TimeoutException {
              await client.capabilities();
            } on CompanionError catch (failure) {
              if (const {
                'pairing_closed',
                'pairing_code',
                'wrong_tls_pin',
                'tls_certificate_time',
              }.contains(failure.code)) {
                await _removePeer();
              }
              rethrow;
            }
            await _savePeer(peer);
          } finally {
            client.close();
          }
        } on FormatException {
          throw StateError(
            'Приглашение не распознано. Скопируйте его заново на ПК.',
          );
        } on CompanionError catch (failure) {
          throw StateError(_remoteMessage(failure));
        } on HandshakeException {
          throw StateError(
            'Не удалось установить защищённое соединение с компьютером.',
          );
        } on IOException {
          throw StateError(
            'Компьютер недоступен. Проверьте сеть и включите приём.',
          );
        } on TimeoutException {
          throw StateError(
            'Компьютер не ответил. Проверьте сеть и включите приём.',
          );
        }
      });

  Future<void> confirmComputerPairing() => _perform(() async {
    final pending = _pendingPeer;
    if (pending == null) return;
    final client = CompanionClient(pending);
    try {
      await client.capabilities();
      await _savePeer(pending);
    } on CompanionError catch (failure) {
      throw StateError(_remoteMessage(failure));
    } on HandshakeException {
      throw StateError(
        'Не удалось установить защищённое соединение с компьютером.',
      );
    } on IOException {
      throw StateError(
        'Компьютер недоступен. Включите приём и повторите сверку.',
      );
    } on TimeoutException {
      throw StateError('Компьютер не ответил. Повторите сверку.');
    } finally {
      client.close();
    }
  });

  Future<void> changeComputerAddress(String address) => _perform(() async {
    final current = _peer ?? _pendingPeer;
    if (current == null) throw StateError('Сначала подключите компьютер');
    final CompanionPeer candidate;
    try {
      candidate = current.withAddress(address);
    } on FormatException {
      throw StateError('Укажите локальный IP и порт из строки приёма на ПК.');
    }
    final client = CompanionClient(candidate);
    try {
      await client.capabilities();
      await _savePeer(candidate);
    } on CompanionError catch (failure) {
      throw StateError(_remoteMessage(failure));
    } on IOException {
      throw StateError(
        'Компьютер по новому адресу недоступен. Проверьте адрес и приём.',
      );
    } on TimeoutException {
      throw StateError('Компьютер по новому адресу не ответил.');
    } finally {
      client.close();
    }
  });

  static const _peerReadError =
      'Телефон не смог прочитать сохранённое сопряжение. Проверьте привязку в спутнике.';

  Future<void> _savePeer(CompanionPeer peer, {bool pending = false}) async {
    try {
      await _channel.invokeMethod<void>('storePeer', {
        'value': jsonEncode({...peer.toJson(), if (pending) 'pending': true}),
      });
    } on PlatformException {
      throw StateError(
        'Телефон не смог сохранить сопряжение. Проверьте хранилище.',
      );
    }
    _pendingPeer = pending ? peer : null;
    _peer = pending ? null : peer;
  }

  Future<void> forgetComputer() => _perform(_removePeer);

  Future<void> _removePeer() async {
    await _channel.invokeMethod<void>('removePeer');
    _peer = null;
    _pendingPeer = null;
  }

  Future<Map<String, String?>> checkOriginals(List<LocalItem> selection) async {
    final results = <String, String?>{};
    await _perform(() async {
      final available = <LocalItem>[];
      for (final item in selection.where((item) => item.canReviewOriginal)) {
        if (_isSavedCopy(item)) {
          results[item.id] = originalReason('used_as_copy');
        } else {
          available.add(item);
        }
      }
      for (var i = 0; i < available.length; i += 20) {
        final batch = available.skip(i).take(20);
        final outcomes = await _trashCall('checkTrash', batch);
        for (final outcome in outcomes) {
          results[outcome['id'] as String] = outcome['state'] == 'eligible'
              ? null
              : originalReason(outcome['reason'] as String?);
        }
      }
    });
    return results;
  }

  Future<void> trashOriginals(List<LocalItem> selection) => _perform(() async {
    final confirmed = <LocalItem>[];
    for (final item in selection.take(20)) {
      final current = _items[item.id];
      if (current == null ||
          !current.canReviewOriginal ||
          _isSavedCopy(current) ||
          current.attempt != item.attempt ||
          current.savedUri != item.savedUri) {
        continue;
      }
      final pending = LocalItem({
        ...current.data,
        'originalState': 'pending',
        'trashOperation': _newId(),
        'originalIssue': null,
      });
      await _record(pending);
      confirmed.add(pending);
    }
    await _finishTrash('trashOriginals', confirmed);
  });

  Future<void> _finishTrash(String method, List<LocalItem> pending) async {
    if (pending.isEmpty) return;
    List<Map<String, Object?>> outcomes;
    try {
      outcomes = await _trashCall(method, pending);
    } on PlatformException {
      // The system might have returned an ambiguous outcome. Keep the journal
      // pending if the process died; a live app can perform a read-only check.
      outcomes = method == 'reconcileTrash'
          ? const []
          : await _trashCall('reconcileTrash', pending);
    }
    final indexed = {for (final outcome in outcomes) outcome['id']: outcome};
    for (final item in pending) {
      final current = _items[item.id] ?? item;
      final outcome = indexed[item.id];
      await _record(
        LocalItem({
          ...current.data,
          'originalState': outcome?['state'] ?? 'uncertain',
          'originalIssue': outcome?['reason'],
          'trashExpires': outcome?['expires'],
        }),
      );
    }
  }

  bool _isSavedCopy(LocalItem item) {
    final target = item.data['trashSource'];
    return target is String &&
        _items.values.any((other) => other.savedUri == target);
  }

  Future<List<Map<String, Object?>>> _trashCall(
    String method,
    Iterable<LocalItem> items,
  ) async {
    final requests = items.map((item) => item.originalRequest).toList();
    if (requests.isEmpty) return const [];
    final response = await _channel.invokeListMethod<Object?>(method, {
      'items': requests,
    });
    return response
            ?.map((row) => (row! as Map).cast<String, Object?>())
            .toList() ??
        const [];
  }

  static String originalReason(String? code) => switch (code) {
    'copy_unavailable' => 'Сохранённая копия недоступна или изменилась.',
    'source_changed' ||
    'source_unavailable' => 'Исходник изменился или больше недоступен.',
    'duplicate_source' =>
      'Две записи относятся к одному исходнику. Выберите одну.',
    'used_as_copy' => 'Этот файл служит сохранённой копией другого задания.',
    'trash_android_version' => 'Корзина из приложения доступна с Android 11. Управляйте оригиналом в галерее или файловом менеджере.',
    'unsupported_source' => 'Android не подтвердил запись оригинала в галерее. Управляйте им в приложении, из которого выбрали файл.',
    _ => 'Не удалось подтвердить доступ к оригиналу и копии.',
  };

  Future<void> select() => _perform(() async {
    _requireJournal();
    final selected = await _channel.invokeListMethod<Object?>('pick');
    if (selected == null || selected.isEmpty) return;
    await _addSelected(selected);
  });

  /// The catalog re-resolves explicit selections before entering the same
  /// durable, content-validating staging path as Android's system picker.
  Future<void> selectCatalog(List<String> uris) => _perform(() async {
    _requireJournal();
    final selected = await resolveCatalogSelection(
      _channel,
      uris,
      cancelled: () => _shouldStop,
    );
    await _addSelected(selected);
  });

  Future<void> _addSelected(List<Object?> selected) async {
    if (_shouldStop) return;
    final pending = selected.map(_selectedItem).toList();
    await _recordAll(pending);
    for (final item in pending) {
      if (_shouldStop) break;
      await _work(item, () => _stage(item));
    }
  }

  static LocalItem _selectedItem(Object? row) {
    final source = (row! as Map).cast<String, Object?>();
    return LocalItem({
      'id': _newId(),
      'phase': LocalPhase.checking.name,
      'uri': source['uri'],
      'name': source['name'],
      'mime': source['mime'],
      'sourceBytes': source['bytes'],
      'modified': source['modified'],
    });
  }

  Future<void> reselectSource(LocalItem item) => _perform(() async {
    final job = _items[item.id];
    if (job == null || !job.needsSourceSelection) return;
    final selected = await _channel.invokeListMethod<Object?>('pick', {
      'multiple': false,
    });
    if (selected == null || selected.length != 1 || _shouldStop) return;
    final source = selected.single! as Map;
    final digest = job.sourceSha256;
    if (digest == null) {
      final replacement = _selectedItem(source);
      await _recordAll([job._excludeFromSelection(), replacement]);
      await _work(replacement, () => _stage(replacement));
      return;
    }

    await _foreground(local: !job.remote, remote: job.remote, () async {
      await _work(job, () async {
        await _call('stage', {
          'id': job.id,
          'uri': source['uri'],
          'expectedDigest': digest,
        });
        if (_shouldStop) return;
        final restored = job.transition(
          job.recoverablePublication
              ? LocalPhase.publishing
              : LocalPhase.queued,
          {'sourceSelectionRequired': null},
        );
        await _record(restored);
        if (_shouldStop) return;
        if (restored.phase == LocalPhase.publishing) {
          await _publish(restored);
        } else if (restored.remote) {
          await _remote(restored);
        } else {
          await _encode(restored);
        }
      });
    });
  });

  Future<void> start({
    required bool photoCompact,
    required bool videoCompact,
    Set<String>? expectedReadyIds,
    required bool keepPhotoMetadata,
    bool onComputer = false,
    GalleryDestination photoDestination = GalleryDestination.photos,
    GalleryDestination videoDestination = GalleryDestination.videos,
  }) => _perform(() async {
    final peer = _peer;
    if (onComputer && peer == null) {
      throw StateError('Сначала подключите компьютер');
    }
    final ready = items
        .where((item) => item.phase == LocalPhase.ready)
        .toList();
    if (expectedReadyIds != null &&
        !setEquals(expectedReadyIds, ready.map((item) => item.id).toSet())) {
      throw StateError('Состав пакета изменился. Откройте сводку заново.');
    }
    if (ready.isEmpty) return;
    if (onComputer &&
        keepPhotoMetadata &&
        ready.any((item) => item.mime == 'image/jpeg')) {
      throw StateError(
        'Текущий профиль ПК требует удалить дату и геометку JPEG',
      );
    }
    for (final item in ready) {
      final target = item.mime == 'image/jpeg'
          ? photoDestination
          : videoDestination;
      try {
        target.validateFor(item.mime!);
        await _channel.invokeMethod<void>('checkDestination', {
          'mime': item.mime,
          'destination': target.toJson(),
        });
      } on FormatException {
        throw StateError('Выберите допустимое место сохранения.');
      } on PlatformException catch (failure) {
        throw StateError(
          '${item.name}\n${failure.message ?? 'Место сохранения недоступно.'}',
        );
      }
      if (_shouldStop) return;
    }
    if (!onComputer) {
      for (final item in ready.where((item) => item.mime == 'video/mp4')) {
        try {
          await _channel.invokeMethod<void>('checkLocalVideo', {'id': item.id});
        } on PlatformException catch (failure) {
          throw StateError(
            '${item.name}\n${failure.message ?? 'Кодер телефона недоступен'}',
          );
        }
        if (_shouldStop) return;
      }
    }
    await _foreground(local: !onComputer, remote: onComputer, () async {
      if (onComputer) {
        final client = CompanionClient(peer!);
        _connection = client;
        try {
          final capabilities = await client.capabilities();
          for (final item in ready) {
            try {
              CompanionClient.checkInput(
                capabilities,
                mime: item.mime,
                profile:
                    (item.mime == 'image/jpeg' ? photoCompact : videoCompact)
                    ? 'compact'
                    : 'quality',
                hasAudio: item.hasAudio,
                bytes: item.sourceBytes,
                videoCodec: item.sourceMedia?.text('videoCodec'),
                audioCodec: item.sourceMedia?.text('audioCodec'),
              );
            } on CompanionError catch (failure) {
              throw StateError('${item.name}\n${_remoteMessage(failure)}');
            }
          }
        } on CompanionError catch (failure) {
          throw StateError(_remoteMessage(failure));
        } on IOException {
          throw StateError(
            'Компьютер недоступен. Проверьте сеть и включите приём.',
          );
        } on TimeoutException {
          throw StateError(
            'Компьютер не ответил. Проверьте сеть и включите приём.',
          );
        } finally {
          client.close();
          _connection = null;
        }
      }
      if (_shouldStop) return;
      final queued = [
        for (final item in ready)
          item.transition(LocalPhase.queued, {
            'compact': item.mime == 'image/jpeg' ? photoCompact : videoCompact,
            'keepPhotoMetadata': item.mime == 'image/jpeg' && keepPhotoMetadata,
            'destination':
                (item.mime == 'image/jpeg'
                        ? photoDestination
                        : videoDestination)
                    .toJson(),
            if (onComputer) 'peerKey': _key(peer!),
          }),
      ];
      await _recordAll(queued);
      await _runQueue(queued);
    });
  });

  Future<void> resume() => _perform(() async {
    final pending = items
        .where((item) => item.interrupted || item.receiptPending)
        .toList();
    if (pending.isEmpty) return;
    await _foreground(
      local: pending.any((item) => !item.remote),
      remote: pending.any((item) => item.remote),
      () async {
        for (final item in pending.where(
          (item) => item.phase == LocalPhase.cancelPending,
        )) {
          if (_shouldStop) return;
          if (item.remote) {
            await _work(item, () => _cancelRemote(item));
          } else {
            await _record(item.transition(LocalPhase.cancelled));
          }
        }
        for (final item in pending) {
          if (item.phase == LocalPhase.cancelPending) continue;
          if (_shouldStop) break;
          if (item.phase == LocalPhase.publishing) {
            await _work(item, () => _publish(item));
          } else if (item.phase == LocalPhase.saved) {
            await _work(item, () => _sendReceipt(item));
          } else if (item.remote) {
            await _work(item, () => _remote(item));
          } else if (item.phase == LocalPhase.checking) {
            await _work(item, () => _stage(item));
          } else {
            await _work(item, () => _encode(item));
          }
        }
      },
    );
  });

  Future<void> retry(LocalItem item) => _perform(() async {
    final job = _items[item.id];
    if (job == null ||
        job.phase != LocalPhase.failed ||
        job.needsSourceSelection) {
      return;
    }
    await _foreground(local: !job.remote, remote: job.remote, () async {
      if (job.data['publicationInvalid'] == true) {
        await _work(job, () => _retryInvalidPublication(job));
      } else if (job.data['resultSha256'] != null &&
          job.data['failedAt'] == 'publishing') {
        await _work(job, () => _publish(job));
      } else if (job.remote) {
        await _work(job, () async {
          if (const {
            'result_corrupt',
            'video_audio_changed',
          }.contains(job.data['errorCode'])) {
            await _cancelDamagedAttempt(job);
          }
          if (_shouldStop) return;
          await _remote(job.transition(LocalPhase.queued, {'attempt': null}));
        });
      } else if (job.data['sourceSha256'] != null) {
        await _work(job, () => _encode(job));
      } else {
        await _work(job, () => _stage(job));
      }
    });
  });

  Future<void> changeDestination(
    LocalItem item,
    GalleryDestination destination,
  ) => _perform(() async {
    final job = _items[item.id];
    if (job == null ||
        !job.canChangeDestination ||
        job.attempt != item.attempt) {
      return;
    }
    destination.validateFor(job.mime!);
    await _channel.invokeMethod<void>('checkDestination', {
      'mime': job.mime,
      'destination': destination.toJson(),
    });
    await _foreground(local: !job.remote, remote: job.remote, () async {
      await _work(job, () async {
        final changed =
            mapEquals(destination.toJson(), job.destination.toJson())
            ? job
            : job.transition(LocalPhase.publishing, {
                'destinationChange': {
                  'operation': _newId(),
                  'destination': destination.toJson(),
                },
              });
        if (!identical(changed, job)) await _record(changed);
        await _publish(changed);
      });
    });
  });

  Future<LocalItem> _finishDestinationChange(LocalItem item) async {
    final change = item.destinationChange!;
    final pending = item.transition(LocalPhase.publishing);
    _active = pending;
    await _record(pending);
    if (_backgroundPaused || _disposed) return pending;
    final result = await _call('changePublicationDestination', {
      'id': item.id,
      'attempt': item.attempt,
      'operation': change['operation'],
      'displayName': item.name,
      'mime': item.mime,
      'resultSha256': item.data['resultSha256'],
      'publicationUri': item.data['publicationUri'],
      'destination': item.destination.toJson(),
      'nextDestination': change['destination'],
      if (item.data['publicationValidation'] != _publicationValidationRevision)
        'verifyPrepared': {
          'sourceSha256': item.sourceSha256,
          'countFrames': !item.remote,
          'keepPhotoMetadata': !item.remote && item.keepPhotoMetadata,
        },
    });
    final LocalItem next;
    if (result['status'] == 'published' &&
        result['sha256'] == item.data['resultSha256'] &&
        result['uri'] is String) {
      next = pending.transition(LocalPhase.saved, {
        'savedUri': result['uri'],
        'savedName': result['name'],
        'location': result['location'],
        'publicationUri': result['uri'],
        'receiptPending': item.remote,
        'destinationChange': null,
      });
    } else if (result['status'] == 'changed') {
      next = pending.transition(LocalPhase.publishing, {
        'destination': change['destination'],
        'publicationUri': null,
        'publicationManaged': true,
        'destinationChange': null,
        'failedAt': null,
      });
    } else {
      throw PlatformException(
        code: 'publication_conflict',
        message: 'Ответ смены места не совпал с заданием. Повторите сверку.',
      );
    }
    _active = next;
    await _record(next);
    return next;
  }

  Future<void> _retryInvalidPublication(LocalItem job) async {
    await _channel.invokeMethod<void>('discardInvalidPublication', {
      'id': job.id,
      'attempt': job.attempt,
      'displayName': job.name,
      'mime': job.mime,
      'destination': job.destination.toJson(),
      'publicationUri': job.data['publicationUri'],
    });
    final renewed = job.transition(LocalPhase.queued, {
      'attempt': null,
      'publicationUri': null,
      'publicationManaged': null,
      'publicationValidation': null,
      'publicationInvalid': null,
      'destinationChange': null,
      'resultSha256': null,
      'outputBytes': null,
      'outputMedia': null,
      'remoteReady': false,
    });
    await _record(renewed);
    if (_shouldStop) return;
    if (renewed.remote) {
      await _remote(renewed);
    } else {
      await _encode(renewed);
    }
  }

  Future<void> _cancelDamagedAttempt(LocalItem job) async {
    CompanionClient? client;
    try {
      client = _clientFor(job);
      _connection = client;
      await _confirmRemoteCancellation(client, job.attempt!);
    } on Object catch (failure) {
      if (!_shouldStop) throw StateError(_remoteMessage(failure));
    } finally {
      client?.close();
      _connection = null;
    }
  }

  Future<void> exclude(LocalItem item) => _perform(() async {
    final job = _items[item.id];
    if (job != null && job.canExclude) {
      await _record(job._excludeFromSelection());
    }
  });

  Future<void> keepCopy(LocalItem item) => _perform(() async {
    final job = _items[item.id];
    if (job == null || job.phase != LocalPhase.review) return;
    await _foreground(local: !job.remote, remote: job.remote, () async {
      await _work(job, () => _publish(job));
    });
  });

  Future<void> skipCopy(LocalItem item) => _perform(() async {
    final job = _items[item.id];
    if (job?.phase != LocalPhase.review) return;
    if (job!.remote) {
      await _cancelRemote(job, rejected: true);
    } else {
      await _record(job.transition(LocalPhase.skipped));
    }
  });

  Future<void> cancelItem(LocalItem item) => _perform(() async {
    final job = _items[item.id];
    if (job != null &&
        job.recoverablePublication &&
        job.attempt == item.attempt) {
      await _foreground(local: !job.remote, remote: job.remote, () async {
        await _work(job, () async {
          await _channel.invokeMethod<void>('cancelPublication', {
            'id': job.id,
            'attempt': job.attempt,
          });
          await _publish(job);
        });
      });
      return;
    }
    if (job == null || !job.canCancelItem || job.attempt != item.attempt) {
      return;
    }
    if (job.remote && job.attempt != null) {
      await _work(job, () => _cancelRemote(job));
    } else {
      await _record(job.transition(LocalPhase.cancelled));
    }
  });

  Future<void> cancel() async {
    final active = _active;
    if (active == null || _shouldStop) return;
    _stopRequested = true;
    final publishing = active.phase == LocalPhase.publishing;
    final hasRemoteAttempt =
        active.canCancelItem && active.remote && active.attempt != null;
    final queued = items
        .where(
          (item) =>
              item.id != active.id &&
              item.attempt == null &&
              (item.phase == LocalPhase.queued ||
                  item.phase == LocalPhase.checking),
        )
        .map((item) => item.transition(LocalPhase.cancelled))
        .toList();
    final changes = [
      if (active.canCancelItem) active.transition(LocalPhase.cancelPending),
      ...queued,
    ];
    final intent = _recordAll(changes, release: false).then((_) => changes);
    final connection = _connection;
    _cancelIntent = intent;
    _notify();
    try {
      if (publishing) {
        await _channel.invokeMethod<void>('cancelPublication', {
          'id': active.id,
          'attempt': active.attempt,
        });
      }
      await intent;
      if (!active.remote && active.canCancelItem) {
        await _channel.invokeMethod<void>('cancel', {
          'id': active.id,
          'attempt': active.attempt,
        });
      }
    } on PlatformException catch (failure) {
      error = failure.message ?? 'Не удалось отменить операцию';
      _notify();
    } on Object {
      error = 'Не удалось записать отмену. Проверьте свободное место.';
      _notify();
    } finally {
      if (hasRemoteAttempt) connection?.close();
    }
  }

  Future<void> open(LocalItem item, {required bool original}) =>
      _perform(() async {
        final mime = item.mime;
        if (mime == null) return;
        final uri = original ? item.uri : await _resultUri(item);
        if (uri == null) return;
        if (!original && item.phase == LocalPhase.saved) {
          final matches = await _channel.invokeMethod<bool>('matches', {
            'uri': uri,
            'sha256': item.data['resultSha256'],
          });
          if (matches != true) {
            throw StateError('Сохранённая копия недоступна или изменилась');
          }
        }
        await _channel.invokeMethod<void>('open', {'uri': uri, 'mime': mime});
      });

  Future<String?> _resultUri(LocalItem item) async {
    return switch (item.phase) {
      LocalPhase.saved => item.savedUri,
      LocalPhase.review => await _channel.invokeMethod<String>('preview', {
        'id': item.id,
        'attempt': item.attempt,
      }),
      _ => null,
    };
  }

  Future<({Uint8List? original, Uint8List? copy})> photoComparison(
    LocalItem item,
  ) async {
    Uint8List? original;
    Uint8List? copy;
    await _perform(() async {
      final photo = _items[item.id];
      if (photo == null || photo.mime != 'image/jpeg') return;
      if (photo.originalState != 'trashed') {
        original = await _photoPreview(photo.uri, photo.sourceSha256);
      }
      try {
        copy = await _photoPreview(
          await _resultUri(photo),
          photo.data['resultSha256'] as String?,
        );
      } on PlatformException {
        // The temporary result may have been removed since verification.
      }
    });
    return (original: original, copy: copy);
  }

  Future<Uint8List?> _photoPreview(String? uri, String? digest) async {
    if (uri == null || digest == null) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('photoPreview', {
        'uri': uri,
        'sha256': digest,
      });
    } on PlatformException {
      return null;
    }
  }

  Future<void> _runQueue(List<LocalItem> queue) async {
    for (final item in queue) {
      if (_shouldStop) break;
      if (item.remote) {
        await _work(item, () => _remote(item));
      } else {
        await _work(item, () => _encode(item));
      }
    }
  }

  Future<void> _stage(LocalItem item) async {
    final job = item.transition(LocalPhase.checking);
    _active = job;
    await _record(job);
    if (_shouldStop) return;
    final details = await _call('stage', {'id': item.id, 'uri': item.uri});
    if (_shouldStop) return;
    await _record(
      job.transition(LocalPhase.ready, {
        'mime': details['mime'],
        'sourceBytes': details['bytes'],
        'sourceSha256': details['sha256'],
        'trashSource': details['trashSource'],
        'sourceMedia': MediaFacts.capture(details['media']),
        'width': details['width'],
        'height': details['height'],
        'hasAudio': details['hasAudio'],
      }),
    );
  }

  Future<void> _encode(LocalItem item) async {
    final stale = item.attempt;
    if (stale != null) {
      await _channel.invokeMethod<void>('discard', {
        'id': item.id,
        'attempt': stale,
      });
    }
    if (_shouldStop) return;
    final attempt = _newId();
    final job = item.transition(LocalPhase.encoding, {
      'attempt': attempt,
      'resultSha256': null,
      'outputBytes': null,
    });
    _active = job;
    await _record(job);
    if (_shouldStop) return;
    progress = null;
    final details = await _call('encode', {
      'id': job.id,
      'attempt': attempt,
      'sourceSha256': job.data['sourceSha256'],
      'compact': job.compact,
      'keepPhotoMetadata': job.keepPhotoMetadata,
    });
    final verified = job.transition(
      details['smaller'] == true ? LocalPhase.publishing : LocalPhase.review,
      {
        'outputBytes': details['bytes'],
        'resultSha256': details['sha256'],
        'publicationValidation': _publicationValidationRevision,
        'sourceMedia':
            MediaFacts.capture(details['sourceMedia']) ??
            job.data['sourceMedia'],
        'outputMedia': MediaFacts.capture(details['media']),
        'outputHasDate': details['hasDate'],
        'outputHasLocation': details['hasLocation'],
      },
    );
    if (_shouldStop) return;
    if (verified.phase == LocalPhase.publishing) {
      await _publish(verified);
    } else {
      await _record(verified);
    }
  }

  Future<void> _publish(LocalItem item) async {
    try {
      await _publishCopy(item);
    } on PlatformException catch (failure) {
      if (failure.code != 'publication_cancelled') rethrow;
      final job = _items[item.id] ?? item;
      if (job.remote) {
        await _cancelRemote(job);
      } else {
        await _record(job.transition(LocalPhase.cancelled));
      }
    }
  }

  Future<void> _publishCopy(LocalItem item) async {
    if (item.destinationChange != null) {
      item = await _finishDestinationChange(item);
      if (_backgroundPaused || _disposed) return;
      if (item.phase == LocalPhase.saved) {
        if (item.remote) await _sendReceipt(item);
        return;
      }
    }
    final current = _items[item.id];
    final recovering =
        current?.attempt == item.attempt &&
        (current?.phase == LocalPhase.publishing ||
            (current?.phase == LocalPhase.failed &&
                current?.data['failedAt'] == 'publishing'));
    var job = item.transition(LocalPhase.publishing, {
      if (!recovering) ...{'publicationManaged': true, 'publicationUri': null},
    });
    _active = job;
    await _record(job);
    if (_backgroundPaused || _disposed) return;
    progress = null;
    final target = {
      'id': job.id,
      'attempt': job.attempt,
      'displayName': job.name,
      'mime': job.mime,
      'destination': job.destination.toJson(),
    };
    var uri = job.data['publicationUri'] as String?;
    if (uri == null) {
      uri = await _channel.invokeMethod<String>('reservePublication', {
        ...target,
        'allowCreate': job.data['publicationManaged'] == true,
      });
      if (uri == null) throw StateError('Не удалось зарезервировать копию');
      job = job.transition(LocalPhase.publishing, {'publicationUri': uri});
      _active = job;
      await _record(job);
    }
    if (_backgroundPaused || _disposed) return;
    final result = await _call('publish', {
      ...target,
      'resultSha256': job.data['resultSha256'],
      'publicationUri': uri,
      if (job.data['publicationValidation'] != _publicationValidationRevision)
        'verifyPrepared': {
          'sourceSha256': job.sourceSha256,
          'countFrames': !job.remote,
          'keepPhotoMetadata': !job.remote && job.keepPhotoMetadata,
        },
    });
    final saved = job.transition(LocalPhase.saved, {
      'savedUri': result['uri'],
      'savedName': result['name'],
      'location': result['location'],
      'receiptPending': job.remote,
    });
    await _record(saved);
    if (saved.remote) await _sendReceipt(saved);
  }

  Future<void> _remote(LocalItem item) async {
    final attempt = item.attempt ?? _newId();
    var job = item.transition(LocalPhase.sending, {
      'attempt': attempt,
      'remoteReady': false,
    });
    _active = job;
    await _record(job);
    CompanionClient? client;
    try {
      _checkRemoteStop();
      client = _clientFor(job);
      _connection = client;
      final recovered = item.attempt == null
          ? null
          : await client.readyResult(attempt);
      _checkRemoteStop();
      final manifest = {
        'item': job.id,
        'attempt': attempt,
        'displayName': String.fromCharCodes(
          job.name
              .replaceAll(
                RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'),
                '',
              )
              .runes
              .take(255),
        ),
        if (job.data['modified'] is int &&
            (job.data['modified'] as int) >= 0 &&
            (job.data['modified'] as int) <= 253402300799)
          'sourceModified': job.data['modified'],
        'bytes': job.sourceBytes,
        'sha256': job.data['sourceSha256'],
        'mime': job.mime,
        if (job.mime == 'video/mp4') 'hasAudio': job.hasAudio,
        'profile': job.compact ? 'compact' : 'quality',
        'keepPhotoMetadata': false,
      };
      Map<String, dynamic> status;
      if (recovered != null) {
        status = recovered;
      } else {
        await client.capabilities();
        _checkRemoteStop();
        status = await client.prepare(attempt, manifest);
      }
      _checkRemoteStop();
      CompanionClient.checkJobIdentity(status, attempt, manifest);
      final identifiers = {
        'id': job.id,
        'attempt': attempt,
        'sourceSha256': job.data['sourceSha256'],
      };
      if (status['state'] == 'awaiting_input') {
        final paths = await _call('remotePaths', identifiers);
        _checkRemoteStop();
        status = await client.upload(
          attempt,
          File(paths['source'] as String),
          job.sourceBytes!,
        );
        CompanionClient.checkJobIdentity(status, attempt, manifest);
      }
      _checkRemoteStop();
      job = job.transition(LocalPhase.onComputer);
      _active = job;
      await _record(job);
      while (status['state'] == 'queued' || status['state'] == 'encoding') {
        _checkRemoteStop();
        await Future<void>.delayed(const Duration(seconds: 1));
        _checkRemoteStop();
        status = await client.status(attempt);
        CompanionClient.checkJobIdentity(status, attempt, manifest);
      }
      _checkRemoteStop();
      if (status['state'] == 'cancelled') {
        await _record(job.transition(LocalPhase.cancelled));
        return;
      }
      if (status['state'] == 'storage_wait') {
        throw CompanionError(status['error'] as String? ?? 'storage_error');
      }
      if (status['state'] == 'failed') {
        final reason = status['error'] as String? ?? 'worker_failed';
        await _record(
          job.transition(LocalPhase.failed, {
            'error': _remoteMessage(CompanionError(reason)),
            'errorCode': diagnosticReason(reason),
          }),
        );
        return;
      }
      if (status['state'] != 'ready' && status['state'] != 'delivered') {
        throw const CompanionError('remote_state');
      }
      final bytes = status['resultBytes'] as int;
      final digest = status['resultSha256'] as String;
      final cleared = status['resultCleared'] == true;
      job = job.transition(LocalPhase.receiving, {'remoteReady': true});
      _active = job;
      await _record(job);
      final paths = await _call('remotePaths', {
        ...identifiers,
        if (!cleared) ...{'bytes': bytes, 'resultSha256': digest},
      });
      if (!cleared && paths['hasResult'] != true) {
        final scratch = File(paths['scratch'] as String);
        _checkRemoteStop();
        await client.download(
          attempt,
          scratch,
          bytes,
          digest,
          verifyStoredResult: const {
            'result_mismatch',
            'result_length',
            'result_missing',
          }.contains(item.data['errorCode']),
        );
      }
      _checkRemoteStop();
      final Map<Object?, Object?> details;
      try {
        details = await _call('verifyReturn', {
          ...identifiers,
          'resultSha256': digest,
          'bytes': bytes,
        });
      } on PlatformException catch (failure) {
        if (cleared && failure.code == 'output_changed') {
          throw const CompanionError('result_cleared');
        }
        rethrow;
      }
      _checkRemoteStop();
      final verified = job.transition(
        details['smaller'] == true ? LocalPhase.publishing : LocalPhase.review,
        {
          'outputBytes': bytes,
          'resultSha256': digest,
          'publicationValidation': _publicationValidationRevision,
          'sourceMedia':
              MediaFacts.capture(details['sourceMedia']) ??
              job.data['sourceMedia'],
          'outputMedia': MediaFacts.capture(details['media']),
          'outputHasDate': details['hasDate'],
          'outputHasLocation': details['hasLocation'],
        },
      );
      if (verified.phase == LocalPhase.review) {
        await _record(verified);
        _checkRemoteStop();
      } else {
        await _publish(verified);
      }
    } on Object catch (failure) {
      if (_disposed || _backgroundPaused) return;
      if (_active?.phase == LocalPhase.publishing) rethrow;
      if (_stopRequested) {
        await _cancelIntent;
        await _cancelRemote(_items[job.id] ?? job);
      } else if (failure case CompanionError(:final code)
          when code == 'result_cleared' || code == 'result_corrupt') {
        await _record(
          job.transition(LocalPhase.failed, {
            'error': _remoteMessage(failure),
            'errorCode': code,
          }),
        );
      } else if (failure is PlatformException) {
        if (!const {
          'no_space',
          'storage_unavailable',
          'resource_limit',
        }.contains(failure.code)) {
          rethrow;
        }
        await _record(
          job.transition(LocalPhase.waiting, {
            'error': failure.message,
            'errorCode': _failureCode(failure),
          }),
        );
      } else if (failure is CompanionError ||
          failure is IOException ||
          failure is TimeoutException) {
        await _record(
          job.transition(LocalPhase.waiting, {
            'error': _remoteMessage(failure),
            'errorCode': _failureCode(failure),
          }),
        );
      } else {
        rethrow;
      }
    } finally {
      client?.close();
      _connection = null;
    }
  }

  void _checkRemoteStop() {
    if (_shouldStop) throw const CompanionError('cancelled');
  }

  Future<void> _cancelRemote(LocalItem job, {bool rejected = false}) async {
    final cancelled = rejected || job.data['rejected'] == true
        ? LocalPhase.skipped
        : LocalPhase.cancelled;
    final attempt = job.attempt;
    if (attempt == null) {
      await _record(job.transition(cancelled));
      return;
    }
    final pending = job.transition(LocalPhase.cancelPending, {
      'rejected': rejected || job.data['rejected'] == true,
    });
    _active = pending;
    if (job.phase != LocalPhase.cancelPending) await _record(pending);
    await _release(pending);
    CompanionClient? client;
    try {
      client = _clientFor(pending);
      await _confirmRemoteCancellation(client, attempt);
    } on Object catch (failure) {
      await _record(
        pending.transition(LocalPhase.cancelPending, {
          'error': _remoteMessage(failure),
          'errorCode': _failureCode(failure),
        }),
      );
      return;
    } finally {
      client?.close();
    }
    await _record(pending.transition(cancelled));
  }

  Future<void> _confirmRemoteCancellation(
    CompanionClient client,
    String attempt,
  ) async {
    final status = await client.cancel(attempt);
    if (status['id'] != attempt || status['state'] != 'cancelled') {
      throw const CompanionError('cancel_unconfirmed');
    }
  }

  Future<void> _sendReceipt(LocalItem job) async {
    if (_backgroundPaused || _disposed) return;
    CompanionClient? client;
    final previousConnection = _connection;
    try {
      final available = await _channel.invokeMethod<bool>('matches', {
        'uri': job.savedUri,
        'sha256': job.data['resultSha256'],
      });
      if (_backgroundPaused || _disposed) return;
      if (available != true) throw const CompanionError('saved_copy_missing');
      client = _clientFor(job);
      _connection = client;
      final reply = await client.receipt(job.attempt!, {
        'item': job.id,
        'attempt': job.attempt,
        'publication': job.attempt,
        'sha256': job.data['resultSha256'],
        'bytes': job.outputBytes,
      });
      if (reply['state'] != 'delivered' ||
          reply['id'] != job.attempt ||
          reply['item'] != job.id ||
          reply['attempt'] != job.attempt ||
          reply['publication'] != job.attempt ||
          reply['resultSha256'] != job.data['resultSha256'] ||
          reply['resultBytes'] != job.outputBytes) {
        throw const CompanionError('receipt_unconfirmed');
      }
      await _record(
        job.transition(LocalPhase.saved, {'receiptPending': false}),
      );
    } on Object catch (failure) {
      if (_backgroundPaused || _disposed) return;
      error = _remoteMessage(failure);
      await _recordAll([
        job.transition(LocalPhase.saved, {'errorCode': _failureCode(failure)}),
      ], release: false);
    } finally {
      client?.close();
      _connection = previousConnection;
    }
  }

  CompanionClient _clientFor(LocalItem job) {
    final peer = _peer;
    if (peer == null || _key(peer) != job.peerKey) {
      throw const CompanionError('wrong_peer');
    }
    return CompanionClient(peer);
  }

  static String _key(CompanionPeer peer) => Sha256.of(ascii.encode(peer.token));

  static String _failureCode(Object failure) => switch (failure) {
    CompanionError(:final code) ||
    PlatformException(:final code) => diagnosticReason(code),
    TimeoutException() => 'transfer_timeout',
    FileSystemException() => storageFailureCode(failure),
    IOException() => 'connection',
    _ => 'other_error',
  };

  static String _remoteMessage(Object failure) => switch (failure) {
    CompanionError(code: 'wrong_tls_pin') => 'Сертификат компьютера не совпал с ожидаемым. Проверьте адрес и сопряжение.',
    CompanionError(code: 'tls_certificate_time') => 'Сертификат ПК ещё не действует или уже истёк. Проверьте дату и время на телефоне и ПК.',
    CompanionError(code: 'protocol_version') => 'Версии телефона и спутника несовместимы. Обновите приложения и повторите.',
    CompanionError(code: 'unsupported_profile') => 'ПК не поддерживает выбранный профиль. Измените профиль или выберите телефон.',
    CompanionError(code: 'file_limit') =>
      'Размер файла превышает предел спутника.',
    CompanionError(code: 'invalid_response') =>
      'Спутник прислал некорректный ответ. Проверьте его версию.',
    CompanionError(code: 'pairing_closed' || 'pairing_code') =>
      'Приглашение недействительно. Скопируйте новое на ПК.',
    CompanionError(code: 'wrong_peer') =>
      'Для задания нужен ранее сопряжённый компьютер.',
    CompanionError(code: 'unauthorized') => 'ПК не подтвердил доступ телефона. Если доступ отозван, уберите сопряжение с телефона и получите новое приглашение на ПК.',
    CompanionError(code: 'input_mismatch') =>
      'Переданный файл не совпал с исходником.',
    CompanionError(code: 'no_space') =>
      'На компьютере мало места. Освободите место и запустите сверку.',
    CompanionError(code: 'companion_quota') => 'Не хватает квоты спутника для исходника и копии. Увеличьте квоту в «Хранилище» на ПК или очистите ненужные копии, затем повторите.',
    CompanionError(code: 'storage_error') =>
      'Хранилище на компьютере недоступно. Проверьте диск и запустите сверку.',
    CompanionError(code: 'result_missing') =>
      'Копия на ПК недоступна. Проверьте файл и запустите сверку.',
    CompanionError(code: 'resource_limit') => 'На ПК не хватило памяти для кодирования. Закройте лишние приложения и повторите сверку.',
    CompanionError(code: 'worker_stalled') => 'Кодирование на ПК перестало продвигаться. Проверьте ПК и повторите сверку.',
    CompanionError(code: 'worker_unavailable') =>
      'Кодер ПК недоступен. Проверьте установку спутника и повторите.',
    CompanionError(code: 'worker_limits_unavailable') => 'Windows не смогла включить ограничения кодера. Перезапустите спутник и запустите сверку.',
    CompanionError(code: 'worker_stopped') => 'Кодер ПК завершился до готовности копии. Запустите сверку, чтобы продолжить.',
    FileSystemException() =>
      storageFailureCode(failure) == 'no_space'
          ? 'На телефоне мало места. Освободите место и запустите сверку.'
          : 'Рабочее хранилище телефона недоступно. Проверьте его и запустите сверку.',
    CompanionError(code: 'new_jobs_paused') => 'На компьютере приостановлен приём новых заданий. Разрешите их в спутнике и запустите сверку.',
    CompanionError(code: 'result_cleared') =>
      'Копия на компьютере очищена. Повтор запустит сжатие исходника заново.',
    CompanionError(code: 'result_corrupt') =>
      'Копия на ПК повреждена. Повтор запустит сжатие исходника заново.',
    CompanionError(code: 'result_mismatch' || 'result_length') =>
      'Полученная копия не совпала с ожидаемой. Сверьте её с ПК.',
    CompanionError(code: 'saved_copy_missing') ||
    PlatformException(
      code: 'io' || 'access',
    ) => 'Сохранённая копия недоступна.',
    CompanionError(code: 'result_identity') =>
      'Ответ ПК относится к другому заданию.',
    CompanionError(code: 'unsupported_jpeg') => 'ПК не обрабатывает JPEG с дополнительными данными или незавершённой записью.',
    CompanionError(code: 'video_audio_changed') =>
      'Кодер ПК изменил параметры звуковой дорожки. Копия не сохранена.',
    CompanionError(code: 'video_aspect_changed') =>
      'Сжатие на ПК изменило пропорции видео. Копия отклонена.',
    CompanionError(code: 'video_color_changed') =>
      'Сжатие на ПК изменило цветовые параметры видео. Копия отклонена.',
    CompanionError(code: 'receipt_unconfirmed') =>
      'ПК не подтвердил квитанцию этой попытки.',
    CompanionError(code: 'already_delivered') =>
      'ПК уже получил подтверждение сохранения копии.',
    CompanionError(code: 'type_mismatch' || 'worker_failed') =>
      'Компьютер не смог обработать файл с этим профилем.',
    CompanionError(code: 'codec_unavailable' || 'invalid_encoding_profile') => 'На компьютере недоступен кодек для этого файла. Можно выбрать сжатие на телефоне.',
    _ => 'Проверьте связь с компьютером и повторите.',
  };

  static String _backgroundMessage(String reason) =>
      reason == 'background_timeout'
      ? 'Android исчерпал лимит фоновой работы. Сверьте задания, чтобы продолжить.'
      : 'Android остановил фоновую работу. Сверьте задания, чтобы продолжить.';

  Future<void> _work(LocalItem item, Future<void> Function() action) async {
    _active = item;
    progress = null;
    _notify();
    try {
      await action();
    } on PlatformException catch (failure) {
      if (_backgroundPaused || _disposed) return;
      final current = _items[item.id] ?? item;
      if (current.phase == LocalPhase.cancelled) rethrow;
      final cancelled =
          failure.code == 'cancelled' ||
          (!current.remote && current.phase == LocalPhase.cancelPending);
      await _record(
        current.transition(
          cancelled ? LocalPhase.cancelled : LocalPhase.failed,
          {
            'failedAt': current.phase == LocalPhase.failed
                ? current.data['failedAt'] ?? current.phase.name
                : current.phase.name,
            if (failure.code == 'publication_invalid')
              'publicationInvalid': true,
            if (item.needsSourceSelection && current.phase == LocalPhase.failed)
              'sourceSelectionRequired': true,
            'error': failure.message ?? failure.code,
            'errorCode': diagnosticReason(failure.code),
          },
        ),
      );
    } finally {
      try {
        final reason = _backgroundReason;
        final current = _items[item.id];
        if (reason != null &&
            !_disposed &&
            !_stopRequested &&
            current != null &&
            current.phase != LocalPhase.cancelPending &&
            (current.interrupted || current.receiptPending)) {
          final message = _backgroundMessage(reason);
          await _recordAll([
            current.transition(current.phase, {
              'error': message,
              'errorCode': reason,
            }),
          ], release: false);
          if (error == message) error = null;
        }
      } finally {
        _active = null;
        progress = null;
        _notify();
      }
    }
  }

  Future<void> _foreground(
    Future<void> Function() action, {
    required bool local,
    required bool remote,
  }) async {
    _foregroundActive = true;
    try {
      final promoted = await _channel.invokeMethod<bool>(
        'beginForegroundWork',
        {'local': local, 'remote': remote},
      );
      try {
        if (_shouldStop) return;
        if (promoted != true) {
          error = 'Фоновая работа недоступна. Оставьте очередь открытой.';
          _notify();
        }
        await action();
      } finally {
        await _channel.invokeMethod<void>('endForegroundWork');
      }
    } finally {
      _foregroundActive = false;
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (busy || _disposed) return;
    busy = true;
    error = null;
    _stopRequested = false;
    _backgroundReason = null;
    _notify();
    try {
      await action();
    } on Object catch (failure) {
      if (_backgroundPaused || _disposed) return;
      error = switch (failure) {
        PlatformException(:final message) => message ?? 'Операция недоступна',
        FileSystemException() =>
          'Журнал заданий недоступен. Проверьте место и повторите.',
        StateError(:final message) => message,
        _ => 'Не удалось прочитать журнал заданий',
      };
    } finally {
      if (_cancelIntent case final intent?) {
        try {
          for (final item in await intent) {
            final current = _items[item.id] ?? item;
            if (item.phase == LocalPhase.cancelled) {
              await _release(current);
            } else if (!current.remote &&
                current.phase == LocalPhase.cancelPending) {
              await _record(current.transition(LocalPhase.cancelled));
            }
          }
        } on Object {
          error = 'Не удалось записать отмену. Проверьте свободное место.';
        }
        _cancelIntent = null;
      }
      busy = false;
      _notify();
    }
  }

  void _requireJournal() {
    if (_journal == null) throw StateError(_journalMismatch);
  }

  Future<void> _record(LocalItem item) => _recordAll([item]);

  Future<void> _recordAll(
    List<LocalItem> changes, {
    bool release = true,
  }) async {
    if (changes.isEmpty) return;
    final write = _journalTail.then((_) => _appendRecords(changes));
    _journalTail = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    await write;
    if (release) {
      for (final item in changes.where((item) => item.canRelease)) {
        await _release(item);
      }
    }
  }

  Future<void> _appendRecords(List<LocalItem> changes) async {
    final entry = changes.length == 1
        ? changes.single.data
        : {'items': changes.map((item) => item.data).toList()};
    await _appendJournal('${jsonEncode(entry)}\n');
    for (final item in changes) {
      _items[item.id] = item;
    }
    _notify();
  }

  Future<void> _appendJournal(String records) async {
    _requireJournal();
    final file = _journal!;
    final offset = _journalLength;
    if (offset > 0 && !await file.exists()) _invalidateJournal();
    final output = await file.open(mode: FileMode.append);
    try {
      if (!await _matchesJournal(output, offset, _lastRecord)) {
        _invalidateJournal();
      }
      final entry = utf8.encode(records);
      final nextOffset = offset + entry.length;
      await output.setPosition(offset);
      try {
        await output.writeFrom(entry);
        await output.flush();
        // Check the path again: an open handle can survive a detached file.
        final RandomAccessFile visible;
        try {
          visible = await file.open();
        } on FileSystemException {
          _invalidateJournal();
        }
        try {
          if (!await _matchesJournal(visible, nextOffset, entry)) {
            _invalidateJournal();
          }
        } finally {
          await visible.close();
        }
      } on Object {
        try {
          await output.truncate(offset);
          await output.flush();
        } on FileSystemException {
          _journal = null;
        }
        rethrow;
      }
      _journalLength = nextOffset;
      _lastRecord = entry;
    } finally {
      await output.close();
    }
  }

  static Future<bool> _matchesJournal(
    RandomAccessFile file,
    int length,
    List<int> lastRecord,
  ) async {
    if (await file.length() != length) return false;
    await file.setPosition(length - lastRecord.length);
    return listEquals(await file.read(lastRecord.length), lastRecord);
  }

  Never _invalidateJournal() {
    _journal = null;
    throw StateError(_journalMismatch);
  }

  Future<void> _release(LocalItem item) async {
    try {
      await _channel.invokeMethod<void>('release', {'id': item.id});
    } on PlatformException catch (failure) {
      error = failure.message ?? 'Не удалось очистить временные данные';
      _notify();
    }
  }

  Future<Map<String, Object?>> _call(
    String method,
    Map<String, Object?> args,
  ) async => (await _channel.invokeMapMethod<String, Object?>(method, args))!;

  static String _newId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    thumbnails.dispose();
    _connection?.close();
    unawaited(_progressSubscription.cancel());
    super.dispose();
  }
}
