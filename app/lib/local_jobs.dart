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
import 'media_viewer.dart';
import 'saved_media_access.dart';
import 'queue_progress.dart';
import 'live_progress.dart';
import 'performance_cache.dart';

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
  String? get colorConversion => data['colorConversion'] as String?;
  bool get keepVideoMetadata => data['keepVideoMetadata'] == true;
  int? videoTarget({required bool compact, bool onComputer = false}) {
    final plan = data['plannedVideoKbps'];
    final value = plan is Map ? plan[compact ? 'compact' : 'quality'] : null;
    return value is int && value > 0
        ? (onComputer ? value.clamp(100, 32000) : value)
        : null;
  }

  int? get width => data['width'] as int?;
  int? get height => data['height'] as int?;
  bool get hasAudio => data['hasAudio'] == true;
  bool get hasDate => data['outputHasDate'] == true;
  bool get hasLocation => data['outputHasLocation'] == true;
  String? get peerKey => data['peerKey'] as String?;
  bool get remote => peerKey != null;
  bool get receiptPending => data['receiptPending'] == true;
  bool get processingTerminal => const {
    LocalPhase.saved,
    LocalPhase.review,
    LocalPhase.failed,
    LocalPhase.skipped,
    LocalPhase.cancelled,
  }.contains(phase);
  bool get remoteReady => data['remoteReady'] == true;
  String? get originalState => data['originalState'] as String?;
  String? get copyTrashState => data['copyTrashState'] as String?;
  bool get canTrashCopy =>
      phase == LocalPhase.saved &&
      savedUri != null &&
      data['resultSha256'] is String &&
      copyTrashState != 'trashed' &&
      copyTrashState != 'pending' &&
      copyTrashState != 'uncertain' &&
      originalState != 'pending';
  bool get canReviewOriginal =>
      phase == LocalPhase.saved &&
      savedUri != null &&
      data['sourceSha256'] is String &&
      data['resultSha256'] is String &&
      copyTrashState != 'trashed' &&
      copyTrashState != 'pending' &&
      copyTrashState != 'uncertain' &&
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
      originalState != 'pending' &&
          originalState != 'uncertain' &&
          copyTrashState != 'pending' &&
          copyTrashState != 'uncertain',
    LocalPhase.skipped || LocalPhase.cancelled => true,
    _ => false,
  };

  bool get canHideFromHistory => switch (phase) {
    LocalPhase.saved =>
      !receiptPending &&
          originalState != 'pending' &&
          originalState != 'uncertain' &&
          copyTrashState != 'pending' &&
          copyTrashState != 'uncertain',
    LocalPhase.skipped || LocalPhase.cancelled || LocalPhase.failed => true,
    _ => false,
  };

  bool get _failedSelection =>
      phase == LocalPhase.failed &&
      data['failedAt'] == 'checking' &&
      sourceSha256 == null &&
      attempt == null;
  bool get selectionFailure =>
      _failedSelection && data['queueConfigured'] != true;

  bool get canExclude => phase == LocalPhase.ready || _failedSelection;
  bool get canReconfigure =>
      phase == LocalPhase.failed &&
      const {
        'metadata_access',
        'metadata_changed',
        'metadata_unsupported',
        'working_copy_required',
        'unsupported_video_target',
        'local_video_color_unsupported',
        'local_video_size_unsupported',
        'local_video_aspect_unsupported',
      }.contains(data['errorCode']);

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
        code == 'source_missing' ||
        (data['failedAt'] == 'checking' && code == 'access') ||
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
  LocalJobs({PerformanceCache? performanceCache})
    : _performance = performanceCache {
    _progressSubscription = _events.receiveBroadcastStream().listen((event) {
      if (event is! Map) return;
      if (event['workInterrupted'] case final String reason) {
        if (!_foregroundActive || _backgroundPaused) return;
        final code = reason == 'background_timeout'
            ? reason
            : 'background_stopped';
        _backgroundReason = code;
        _connection?.close();
        _batchPreflightConnection?.close();
        error = _backgroundMessage(code);
        _notify();
      } else if (event['id'] == _active?.attempt) {
        if (event['phase'] case final String phase) {
          if (_codecPhase == 'encoding' && phase == 'validating_output') {
            _codecMilliseconds = _liveClock.elapsedMicroseconds / 1000;
          }
          if (phase == 'encoding') _codecMilliseconds = null;
          _codecPhase = phase;
          _stepClock
            ..reset()
            ..start();
          if (phase == 'encoding') _softwarePass = event['software'] == true;
          _liveProgress.reset();
          _liveWasReliable = false;
          _liveFirstReliableAt = null;
          if (phase == 'encoding') _liveProgress.add(0, 0);
          _liveClock
            ..reset()
            ..start();
          progress = null;
          _stepFraction = null;
        }
        if (event['progress'] case final num value) {
          if (_codecPhase == null) {
            _codecPhase = 'encoding';
            _liveClock
              ..reset()
              ..start();
          }
          if (_codecPhase == 'encoding' &&
              value.isFinite &&
              value >= 0 &&
              value <= 1) {
            progress = value.toDouble();
            _stepFraction = progress;
            _liveProgress.add(progress!, _liveClock.elapsedMilliseconds);
          }
        }
        _startLiveTicker();
        _notify();
      }
    }, onError: (Object _) {});
  }

  static const _channel = MethodChannel('smartcompressor/media');
  static const _events = EventChannel('smartcompressor/media/progress');
  static final _random = Random.secure();
  static const _publicationValidationRevision = 3;

  final thumbnails = SelectionThumbnails();
  final _items = <String, LocalItem>{};
  final _hiddenHistory = <String>{};
  late final StreamSubscription<Object?> _progressSubscription;
  static const _journalMismatch =
      'Журнал заданий отсутствует или изменился. Восстановите его и откройте приложение снова.';

  File? _journal;
  int _journalLength = 0;
  List<int> _lastRecord = const [];
  Sha256 _journalHash = Sha256();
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
  CompanionClient? _batchPreflightConnection;

  bool busy = false;
  bool _queueRunning = false;
  bool _startingBatch = false;
  bool _selecting = false;
  bool _selectionCancelled = false;
  final _selectionIds = <String>{};
  bool get canCancelSelection =>
      _selecting && !_selectionCancelled && _selectionIds.isNotEmpty;
  bool _queuePaused = false;
  bool _foregroundLocal = false, _foregroundRemote = false;
  int _foregroundUsers = 0;
  Future<void>? _queuePump;
  final _queueIds = <String>[];
  final _fileActions = <String>{};
  final _copying = <String>{};
  final _copyCancelled = <String>{};
  bool copying(LocalItem item) => _copying.contains(item.id);
  bool copyCancelPending(LocalItem item) => _copyCancelled.contains(item.id);
  final _startingIds = <String>{};
  String? _dispatchingId;
  final _sessionIds = <String>{};
  int _completionSequence = 0;
  final _legacyCompletedOrder = <String, int>{};
  int completedOrder(LocalItem item) =>
      item.data['completedOrder'] as int? ??
      _legacyCompletedOrder[item.id] ??
      0;
  final _stepMilliseconds = <String, Map<String, double>>{};
  final _finishedSteps = <String>{};
  String? _step;
  double? _stepFraction;
  final _liveProgress = LiveProgress();
  final _liveClock = Stopwatch();
  final _stepClock = Stopwatch();
  PerformanceCache? _performance;
  final _remoteProfiles = <String, String>{};
  final _jobRemoteProfiles = <String, String>{};
  final _unconfirmedRemoteJobs = <String>{};
  int? _remoteProgressAge;
  String? _observedRemoteIdentity;
  final _remoteReceiptClock = Stopwatch();
  double? _codecMilliseconds;
  bool _liveWasReliable = false;
  int? _liveFirstReliableAt;
  Timer? _liveTicker;
  String? _codecPhase;
  bool _softwarePass = false;
  void _startLiveTicker() {
    _liveTicker ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || _active == null) {
        _liveTicker?.cancel();
        _liveTicker = null;
      } else {
        _notify();
      }
    });
  }

  String get progressStage => _step == 'computer'
      ? (_codecPhase == 'encoding' ? 'Сжимаем на ПК' : 'Ожидаем ПК')
      : _step == 'upload'
      ? 'Передаём на ПК'
      : _step == 'download'
      ? 'Получаем копию'
      : _step == 'verify'
      ? 'Проверяем копию'
      : _step == 'publish'
      ? 'Сохраняем копию'
      : _step == 'prepare'
      ? 'Проверяем исходник'
      : switch (_codecPhase) {
          'validating_input' => 'Проверяем исходник',
          'validating_output' => 'Проверяем копию',
          'encoding' =>
            _softwarePass
                ? 'Повторное сжатие с сохранением цвета'
                : 'Сжимаем видео',
          _ => 'Обрабатываем файлы',
        };
  QueueEstimate get overallProgress {
    if (_queueRunning &&
        _codecPhase == 'validating_output' &&
        _step == 'compress') {
      return const QueueEstimate(
        null,
        null,
      ); // This phase has no measured fraction.
    }
    final estimate = estimateQueue(
      queueItems.map(_cost).toList(),
      const [], // Imported journal rows never train this installation.
      activeId: activeId,
      activeStep: _step,
      fraction: _stepFraction,
      finishedSteps: _finishedSteps,
      model: _performance?.rate,
    );
    final current = _active == null ? null : _items[_active!.id] ?? _active;
    final cost = current == null ? null : _cost(current);
    final units =
        cost?.units[current?.remote == true ? 'computer' : 'compress'];
    final prior = cost == null ? null : _performance?.rate(cost.group, 'codec');
    final referenceRate = prior == null || units == null || units <= 0
        ? null
        : 1 / (prior.millisecondsPerUnit * units);
    final remoteStalled =
        _queueRunning &&
        current?.remote == true &&
        _codecPhase == 'encoding' &&
        _remoteProgressAge != null &&
        _remoteProgressAge! + _remoteReceiptClock.elapsedMilliseconds > 5000;
    final codecStalled =
        remoteStalled ||
        (_queueRunning &&
            (_step == 'compress' || _step == 'computer') &&
            _codecPhase == 'encoding' &&
            _liveProgress.stalled(
              _liveClock.elapsedMilliseconds,
              referenceRate: referenceRate,
            ));
    if (_queueRunning &&
        (_step == 'compress' || _step == 'computer') &&
        _codecPhase == 'encoding' &&
        _active?.mime == 'video/mp4') {
      final active = _items[_active!.id] ?? _active!,
          fraction = _liveProgress.fraction;
      if (fraction != null) {
        final now = _liveClock.elapsedMilliseconds;
        final rate = _liveProgress.rate(now);
        if (rate != null) {
          _liveWasReliable = true;
          _liveFirstReliableAt ??= now;
        }
        final blend = blendCodecEstimate(
          units: units ?? -1,
          prior: _liveWasReliable && rate == null ? null : prior,
          liveRate: rate,
          elapsedMs: now,
          liveAgeMs: _liveFirstReliableAt == null
              ? 0
              : now - _liveFirstReliableAt!,
        );
        final fullMs = codecStalled ? null : blend.fullMilliseconds;
        final rows = queueItems
            .where(
              (item) =>
                  !item.processingTerminal || item.phase == LocalPhase.saved,
            )
            .toList();
        final activeCost = _cost(active);
        final workStep = active.remote ? 'computer' : 'compress';
        final activeUnits = activeCost.units[workStep] ?? -1;
        final sameVideoWork =
            activeUnits > 0 &&
            (!active.remote || _performanceGroup(active) != null) &&
            rows.every(
              (item) =>
                  item.mime == 'video/mp4' &&
                  item.remote == active.remote &&
                  _cost(item).group == activeCost.group &&
                  (_cost(item).units[workStep] ?? -1) > 0,
            );
        if (sameVideoWork && rows.length > 1) {
          double total = 0, done = 0;
          for (final item in rows) {
            final units = _cost(item).units[workStep]!;
            total += units;
            if (item.phase == LocalPhase.saved ||
                item.data['resultSha256'] != null && item.id != active.id) {
              done += units;
            } else if (item.id == active.id) {
              done += units * fraction;
            }
          }
          final remainingMs = fullMs == null
              ? null
              : (total - done) / activeUnits * fullMs;
          return QueueEstimate(
            done / total,
            remainingMs != null && remainingMs.isFinite && remainingMs > 0
                ? predictionDuration(remainingMs)
                : null,
            scope: QueueEstimateScope.encodingQueue,
            initial: !codecStalled && blend.initial,
            stalled: codecStalled,
          );
        }
        return QueueEstimate(
          fraction,
          fullMs == null || fraction >= 1
              ? null
              : predictionDuration((1 - fraction) * fullMs),
          scope: QueueEstimateScope.currentEncoding,
          initial: !codecStalled && blend.initial,
          stalled: codecStalled,
        );
      }
    }
    if (_queueRunning &&
        _step != null &&
        _stepClock.elapsed > const Duration(seconds: 5)) {
      return QueueEstimate(estimate.fraction, null, stalled: true);
    }
    return !_queueRunning && queueItems.any((item) => !item.processingTerminal)
        ? QueueEstimate(estimate.fraction, null)
        : estimate;
  }

  QueueCost _cost(LocalItem item) {
    final media = item.sourceMedia;
    final bytes = item.sourceBytes?.toDouble() ?? -1;
    final pixels = item.width != null && item.height != null
        ? item.width! * item.height!
        : -1;
    final duration = media?.integer('durationMs');
    final work = item.mime == 'video/mp4'
        ? (duration != null && pixels > 0 ? pixels * duration.toDouble() : -1.0)
        : pixels.toDouble();
    final measured = item.data['performanceMs'];
    return QueueCost(
      id: item.id,
      group:
          _performanceGroup(item, media: media) ??
          'unprofiled:${item.peerKey ?? 'local'}:${item.mime}:${item.compact}:${item.keepPhotoMetadata}:${item.keepVideoMetadata}:${item.data['copyBeforeCompression'] == true}:${item.sourceMedia?.text('videoCodec')}:${_performanceRoute(item)}',
      units: {
        'prepare': item.data['preparationPlanned'] == true ? bytes : 0,
        if (item.remote) ...{
          'upload': bytes,
          'computer': work,
          'download': bytes,
          'verify': bytes,
        } else
          'compress': work,
        'publish': bytes,
      },
      measured: measured is Map
          ? {
              for (final entry in measured.entries)
                if (entry.key is String && entry.value is num)
                  entry.key as String: (entry.value as num).toDouble(),
            }
          : const {},
      done: item.phase == LocalPhase.saved,
      terminal: item.processingTerminal,
    );
  }

  String _performanceRoute(LocalItem item) {
    if (item.remote) return 'pc-mf';
    return item.id == activeId && _softwarePass ||
            item.data['softwareFallback'] == true
        ? 'android-software'
        : 'android-default';
  }

  String? _performanceGroup(LocalItem item, {MediaFacts? media}) {
    final cache = _performance;
    if (cache == null) return null;
    final remote = item.remote
        ? _jobRemoteProfiles[item.id] ?? _remoteProfiles[item.peerKey]
        : null;
    if (item.remote &&
        (remote == null ||
            _unconfirmedRemoteJobs.contains(item.id) ||
            _peer == null ||
            item.peerKey != _key(_peer!))) {
      return null;
    }
    media ??= item.sourceMedia;
    final duration = media?.integer('durationMs'),
        frames = media?.integer('frameCount');
    final fps =
        media?.decimal('nominalFrameRate') ??
        (duration != null && duration > 0 && frames != null
            ? frames * 1000 / duration
            : null);
    return performanceGroup(
      executor: cache.executor(remote),
      mime: item.mime ?? '',
      inputCodec: media?.text('videoCodec'),
      width: item.width,
      height: item.height,
      fps: fps,
      compact: item.compact,
      metadata: item.mime == 'video/mp4'
          ? item.keepVideoMetadata
          : item.keepPhotoMetadata,
      workingCopy: item.data['copyBeforeCompression'] == true,
      route: _performanceRoute(item),
      audio: item.hasAudio,
      targetKbps: item.mime == 'video/mp4'
          ? item.videoTarget(compact: item.compact, onComputer: item.remote)
          : null,
      audioCodec: media?.text('audioCodec'),
      colorSpace: media?.text('colorSpace'),
    );
  }

  void _rememberRemoteProfile(
    CompanionPeer peer,
    Map<String, dynamic> capabilities,
  ) {
    final profile = capabilities['performanceProfile'];
    final key = _key(peer);
    _remoteProfiles.remove(key);
    final identity = remoteExecutorProfile(peer.pairingId, profile);
    if (identity != null) _remoteProfiles[key] = identity;
  }

  void _observeRemotePerformance(
    CompanionPeer peer,
    LocalItem job,
    Map<String, dynamic> status,
  ) {
    final value = RemotePerformanceSample.parse(
      status['performance'],
      peer.pairingId,
      _remoteProfiles[_key(peer)],
    );
    if (value == null) {
      _unconfirmedRemoteJobs.add(job.id);
      _jobRemoteProfiles.remove(job.id);
      _liveProgress.reset();
      _codecPhase = null;
      _codecMilliseconds = null;
      _notify();
      return;
    }
    if (!value.confirmed) {
      _unconfirmedRemoteJobs.add(job.id);
      _jobRemoteProfiles.remove(job.id);
      _codecMilliseconds = null;
    } else {
      _unconfirmedRemoteJobs.remove(job.id);
      _jobRemoteProfiles[job.id] = value.identity!;
    }
    if (_codecPhase != 'encoding' ||
        _observedRemoteIdentity != value.identity) {
      _codecPhase = 'encoding';
      _liveWasReliable = false;
      _liveFirstReliableAt = null;
      _liveProgress.reset();
      _liveClock
        ..reset()
        ..start();
    }
    _observedRemoteIdentity = value.identity;
    _remoteProgressAge = value.ageMs;
    _remoteReceiptClock
      ..reset()
      ..start();
    _stepFraction = value.fraction;
    progress = value.fraction;
    _liveProgress.add(value.fraction, _liveClock.elapsedMilliseconds);
    if (value.confirmed &&
        value.codecMilliseconds != null &&
        {'ready', 'delivered'}.contains(status['state'])) {
      _codecMilliseconds = value.codecMilliseconds;
    }
    _notify();
  }

  Future<void> _loadPerformanceCache() async {
    if (_performance != null || !Platform.isAndroid) return;
    try {
      final context = await _channel.invokeMapMethod<String, Object?>(
        'performanceCacheContext',
      );
      if (context?['directory'] is! String ||
          context?['installation'] is! String) {
        return;
      }
      final installation = context!['installation'] as String;
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(installation)) return;
      _performance = await PerformanceCache.open(
        File('${context['directory']}/rates.json'),
        installation,
      );
    } on Object {
      /* Cache unavailable: retain live-only progress. */
    }
  }

  Future<void> _learnPerformance(LocalItem saved) async {
    final cache = _performance, group = _performanceGroup(saved);
    if (cache == null ||
        group == null ||
        saved.phase != LocalPhase.saved ||
        saved.data['publicationValidation'] != _publicationValidationRevision ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(saved.sourceSha256 ?? '') ||
        !RegExp(r'^[a-f0-9]{64}$')
            .hasMatch(saved.data['resultSha256'] as String? ?? '') ||
        saved.data['captureMetadataVerified'] != true) {
      return;
    }
    final elapsed = _stepMilliseconds[saved.id];
    if (elapsed == null || !elapsed.containsKey('publish')) return;
    final cost = _cost(saved);
    for (final step in elapsed.entries) {
      if (saved.remote && step.key == 'computer') {
        continue; // Queue wait is not encoder throughput.
      }
      final units = cost.units[step.key];
      if (units != null) cache.learn(group, step.key, units, step.value);
    }
    final units = cost.units[saved.remote ? 'computer' : 'compress'];
    if (_codecMilliseconds != null && units != null) {
      cache.learn(group, 'codec', units, _codecMilliseconds!);
    }
    await cache.save();
  }

  Future<T> _timed<T>(
    LocalItem item,
    String step,
    Future<T> Function() action,
  ) async {
    if (activeId == item.id) {
      _step = step;
      _stepClock
        ..reset()
        ..start();
      _stepFraction = null;
      _notify();
    }
    final watch = Stopwatch()..start();
    try {
      return await action();
    } finally {
      _stepMilliseconds.putIfAbsent(item.id, () => {})[step] =
          watch.elapsedMicroseconds / 1000;
      if (activeId == item.id) {
        _finishedSteps.add(step);
        _stepFraction = null;
        _notify();
      }
    }
  }

  void _transferProgress(int completed, int total) {
    if (total > 0 && completed / total > (_stepFraction ?? -1)) {
      _stepClock
        ..reset()
        ..start();
    }
    _stepFraction = total > 0 ? completed / total : null;
    _notify();
  }

  List<LocalItem> get queueItems => [for (final id in _sessionIds) ?_items[id]];
  bool get queueRunning => _queueRunning;
  bool get canSelect =>
      canReadHistory &&
      !_disposed &&
      !_selecting &&
      !_startingBatch &&
      (!busy || _queueRunning) &&
      (!_queueRunning || !_shouldStop);
  bool get canEnqueue =>
      canReadHistory &&
      !_disposed &&
      !_startingBatch &&
      !_selecting &&
      !_queuePaused &&
      (!busy || _queueRunning) &&
      (!_queueRunning || !_shouldStop);
  bool itemBusy(LocalItem item) =>
      _active?.id == item.id ||
      _dispatchingId == item.id ||
      _startingIds.contains(item.id) ||
      _fileActions.contains(item.id) ||
      item.originalState == 'pending' ||
      item.copyTrashState == 'pending';
  double? progress;
  String? error;
  List<LocalItem> get items => List.unmodifiable(_items.values);
  List<LocalItem> get visibleItems =>
      _items.values.where((item) => !_hiddenHistory.contains(item.id)).toList();
  List<LocalItem> get hiddenItems =>
      _items.values.where((item) => _hiddenHistory.contains(item.id)).toList();

  final _savedAccess =
      <
        String,
        ({String fingerprint, DateTime checked, SavedMediaAccess value})
      >{};
  final _accessPending = <String>{};
  Future<void> _accessTail = Future<void>.value();
  String _accessFingerprint(LocalItem item) => jsonEncode([
    item.uri,
    item.savedUri,
    item.sourceSha256,
    item.data['resultSha256'],
    item.sourceBytes,
    item.outputBytes,
    item.originalState,
    item.copyTrashState,
  ]);
  SavedMediaAccess savedAccess(LocalItem item) {
    final cached = _savedAccess[item.id];
    if (cached != null && cached.fingerprint == _accessFingerprint(item)) {
      return cached.value;
    }
    return SavedMediaAccess(
      item.originalState == 'trashed'
          ? SavedAccess.trashed
          : SavedAccess.checking,
      item.copyTrashState == 'trashed'
          ? SavedAccess.trashed
          : SavedAccess.checking,
    );
  }

  Future<void> refreshSavedAccess(
    Iterable<LocalItem> selection, {
    bool force = false,
  }) async {
    final now = DateTime.now();
    final candidates = selection.where((item) {
      final cached = _savedAccess[item.id];
      return item.phase == LocalPhase.saved &&
          !_accessPending.contains(item.id) &&
          !itemBusy(item) &&
          (force ||
              cached == null ||
              cached.fingerprint != _accessFingerprint(item) ||
              now.difference(cached.checked) > const Duration(seconds: 30));
    }).toList();
    if (candidates.isEmpty || _disposed) return;
    _accessPending.addAll(candidates.map((e) => e.id));
    final previous = _accessTail;
    final completed = Completer<void>();
    _accessTail = completed.future;
    await previous;
    try {
      for (
        var start = 0;
        start < candidates.length && !_disposed;
        start += 10
      ) {
        final batch = candidates.skip(start).take(10).toList();
        final fingerprints = {
          for (final item in batch) item.id: _accessFingerprint(item),
        };
        List<dynamic>? reply;
        try {
          reply = await _channel.invokeMethod<List<dynamic>>(
            'inspectSavedMedia',
            {
              'items': [
                for (final item in batch) ...[
                  {'uri': item.uri, 'bytes': item.sourceBytes},
                  if (item.savedUri != null)
                    {'uri': item.savedUri, 'bytes': item.outputBytes},
                ],
              ],
            },
          );
        } on Object {
          // Old/unsupported bridge and revoked access are unknown, never deleted.
        }
        // The native map preserves request order. URI alone is insufficient:
        // two historical versions can share a URI but expect different sizes.
        final expected = batch.fold<int>(
          0,
          (n, item) => n + (item.savedUri == null ? 1 : 2),
        );
        var index = 0;
        Object? next(String uri) {
          final i = index++;
          if (reply?.length != expected) return null;
          final row = reply![i];
          return row is Map && row['uri'] == uri ? row : null;
        }

        for (final item in batch) {
          final originalAccess = next(item.uri);
          final copyAccess = item.savedUri == null
              ? null
              : next(item.savedUri!);
          final current = _items[item.id];
          if (current == null ||
              _accessFingerprint(current) != fingerprints[item.id]) {
            continue;
          }
          _savedAccess[item.id] = (
            fingerprint: fingerprints[item.id]!,
            checked: now,
            value: SavedMediaAccess(
              SavedMediaAccess.read(originalAccess, item.originalState),
              SavedMediaAccess.read(copyAccess, item.copyTrashState),
            ),
          );
        }
        _notify();
      }
    } finally {
      _accessPending.removeAll(candidates.map((e) => e.id));
      completed.complete();
    }
  }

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

  Future<bool?> requestMediaLocation() =>
      _channel.invokeMethod<bool>('requestMediaLocation');

  Future<void> initialize() => _perform(() async {
    _legacyCompletedOrder.clear();
    _journal = null;
    final root = (await _channel.invokeMethod<String>('storageRoot'))!;
    final file = File('$root/jobs.jsonl');
    await file.parent.create(recursive: true);
    final restored = <String, LocalItem>{};
    final hidden = <String>{};
    final readLength = await file.exists() ? await file.length() : 0;
    final digest = Sha256();
    var validLength = 0;
    List<int> lastRecord = const [];
    await for (final record in completeJournalRecords(file, readLength)) {
      validLength += record.length;
      digest.add(record);
      lastRecord = record;
      final data = (jsonDecode(utf8.decode(record)) as Map)
          .cast<String, Object?>();
      if (data.containsKey('hiddenHistory')) {
        hidden.addAll(historyIds(data['hiddenHistory']));
        continue;
      }
      if (data.containsKey('restoredHistory')) {
        hidden.removeAll(historyIds(data['restoredHistory']));
        continue;
      }
      for (final row in androidJournalItems(data)) {
        final item = LocalItem(row);
        if (item.phase == LocalPhase.saved) {
          final order =
              item.data['completedOrder'] as int? ??
              _legacyCompletedOrder[item.id] ??
              ++_completionSequence;
          if (order > _completionSequence) _completionSequence = order;
          _legacyCompletedOrder[item.id] = order;
        }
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
    if (validLength != readLength) {
      final output = await file.open(mode: FileMode.append);
      try {
        if (await output.length() != readLength) {
          throw StateError(_journalMismatch);
        }
        await output.truncate(validLength);
        await output.flush();
      } finally {
        await output.close();
      }
    }
    _journalLength = validLength;
    _lastRecord = lastRecord;
    _journalHash = digest;
    _items
      ..clear()
      ..addAll(restored);
    _hiddenHistory
      ..clear()
      ..addAll(hidden);
    _journal = file;
    await _loadPerformanceCache();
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
    for (final item
        in items.where((item) => item.copyTrashState == 'pending').toList()) {
      await _finishCopyTrash('reconcileTrash', item);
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
      // Serialize the safety check with appends (including history visibility).
      // The complete byte stream must match the journal we replayed and wrote.
      final check = _journalTail.then((_) async {
        _requireJournal();
        final file = _journal!;
        if (!await file.exists() || await file.length() != _journalLength) {
          _invalidateJournal();
        }
        final digest = Sha256();
        await for (final chunk in file.openRead(0, _journalLength)) {
          digest.add(chunk);
        }
        if (digest.close() != _journalHash.snapshot() ||
            await file.length() != _journalLength) {
          _invalidateJournal();
        }
      });
      _journalTail = check.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await check;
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

  Future<void> clearHistory(Set<String> confirmed) async {
    await setHistoryHidden(confirmed, true);
  }

  /// Journal-only visibility. Serialized with queue/trash writes; records and all
  /// media/dedup protections survive hiding and app restart.
  Future<bool> setHistoryHidden(Set<String> confirmed, bool hidden) async {
    var changed = false;
    final write = _journalTail.then((_) async {
      if (_disposed) return;
      final ids = _items.values
          .where(
            (item) =>
                confirmed.contains(item.id) &&
                item.canHideFromHistory &&
                !itemBusy(item) &&
                _hiddenHistory.contains(item.id) != hidden,
          )
          .map((item) => item.id)
          .toList();
      if (ids.isEmpty) return;
      await _appendJournal(
        '${jsonEncode({hidden ? 'hiddenHistory' : 'restoredHistory': ids})}\n',
      );
      if (hidden) {
        _hiddenHistory.addAll(ids);
      } else {
        _hiddenHistory.removeAll(ids);
      }
      changed = true;
      _notify();
    });
    _journalTail = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    try {
      await write;
    } on Object catch (failure) {
      error = failure is StateError
          ? failure.message
          : 'Не удалось изменить историю. Попробуйте снова.';
      _notify();
    }
    return changed;
  }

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
    await _fileAction(selection, () async {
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

  Future<void> trashOriginals(List<LocalItem> selection) =>
      _fileAction(selection, () async {
        final confirmed = <LocalItem>[];
        for (final item in selection) {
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
      if (outcome?['state'] == 'trashed') {
        // Both result cards describe the same stable original. Only propagate
        // a confirmed system outcome, never an identity guess or a denial.
        for (final related
            in items
                .where(
                  (other) =>
                      other.id != item.id &&
                      other.data['trashSource'] != null &&
                      other.data['trashSource'] == item.data['trashSource'] &&
                      other.sourceSha256 == item.sourceSha256,
                )
                .toList()) {
          await _record(
            LocalItem({
              ...related.data,
              'originalState': 'trashed',
              'originalIssue': null,
              'trashExpires': outcome?['expires'],
            }),
          );
        }
      }
    }
  }

  Map<String, Object?> _copyTrashRequest(LocalItem item) => {
    'id': item.id,
    'operation': item.data['copyTrashOperation'],
    'source': item.savedUri,
    'target': item.savedUri,
    'sourceHash': item.data['resultSha256'],
    'copy': item.savedUri,
    'copyHash': item.data['resultSha256'],
    'copyOnly': true,
    'lossConfirmed': true,
  };

  /// Caller has shown an explicit last-copy warning. Native rechecks the exact
  /// owned output's hash and acquires its exclusive lease before the OS prompt.
  Future<void> trashCopy(LocalItem item) => _fileAction([item], () async {
    final current = _items[item.id];
    if (current == null ||
        !current.canTrashCopy ||
        current.savedUri != item.savedUri ||
        current.data['resultSha256'] != item.data['resultSha256']) {
      return;
    }
    final pending = LocalItem({
      ...current.data,
      'copyTrashState': 'pending',
      'copyTrashOperation': _newId(),
      'copyTrashIssue': null,
    });
    await _record(pending);
    await _finishCopyTrash('trashOriginals', pending);
  });

  Future<void> _finishCopyTrash(String method, LocalItem item) async {
    Future<List<Object?>?> call(String name) =>
        _channel.invokeListMethod<Object?>(name, {
          'items': [_copyTrashRequest(item)],
        });
    List<Object?>? rows;
    try {
      rows = await call(method);
    } on PlatformException {
      rows = method == 'reconcileTrash' ? null : await call('reconcileTrash');
    }
    final outcome =
        rows?.length == 1 &&
            rows!.single is Map &&
            (rows.single! as Map)['id'] == item.id
        ? rows.single! as Map
        : null;
    final current = _items[item.id] ?? item;
    await _recordAll([
      for (final related in _items.values)
        if (related.id == current.id ||
            related.savedUri == current.savedUri &&
                related.data['resultSha256'] == current.data['resultSha256'])
          LocalItem({
            ...related.data,
            'copyTrashState': outcome?['state'] ?? 'uncertain',
            'copyTrashIssue': outcome?['reason'],
            'copyTrashExpires': outcome?['expires'],
          }),
    ]);
  }

  /// Explicit read-only reconciliation of an earlier system trash operation.
  /// Does not issue a new prompt or restore/delete a media file.
  Future<void> reconcileSavedTrash(LocalItem item) =>
      _fileAction([item], () async {
        var current = _items[item.id];
        if (current == null || current.phase != LocalPhase.saved) return;
        if (current.originalState == 'trashed' ||
            current.originalState == 'uncertain') {
          await _finishTrash('reconcileTrash', [current]);
        }
        current = _items[item.id];
        if (current != null &&
            (current.copyTrashState == 'trashed' ||
                current.copyTrashState == 'uncertain')) {
          await _finishCopyTrash('reconcileTrash', current);
        }
      });

  bool _isSavedCopy(LocalItem item) {
    final target = item.data['trashSource'];
    return target is String &&
        _items.values.any(
          (other) =>
              other.savedUri == target && other.copyTrashState != 'trashed',
        );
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
    'access' => 'Android не предоставил доступ. Выберите файл заново и подтвердите системный запрос.',
    'source_trashed' => 'Оригинал уже в системной корзине.',
    'copy_trashed' => 'Эта сжатая копия уже в системной корзине.',
    'copy_unavailable' => 'Сохранённая копия недоступна или изменилась.',
    'source_changed' ||
    'source_unavailable' => 'Исходник изменился или больше недоступен.',
    'duplicate_source' =>
      'Две записи относятся к одному исходнику. Выберите одну.',
    'used_as_copy' => 'Этот файл служит сохранённой копией другого задания.',
    'file_in_use' => 'Этот файл сейчас используется. Остальные файлы можно обработать отдельно.',
    'trash_android_version' => 'Корзина из приложения доступна с Android 11. Управляйте оригиналом в галерее или файловом менеджере.',
    'unsupported_source' => 'Android не подтвердил запись оригинала в галерее. Управляйте им в приложении, из которого выбрали файл.',
    _ => 'Не удалось подтвердить доступ к оригиналу и копии.',
  };

  Future<void> select() => _selectionAction(() async {
    _requireJournal();
    final selected = await _channel.invokeListMethod<Object?>('pick');
    if (selected == null || selected.isEmpty) return;
    await _addSelected(selected);
  });

  /// The catalog re-resolves explicit selections before entering the same
  /// durable, content-validating staging path as Android's system picker.
  Future<void> selectCatalog(
    List<String> uris, {
    Map<String, String> names = const {},
  }) => _selectionAction(() async {
    _requireJournal();
    final selected = await resolveCatalogSelection(
      _channel,
      uris,
      cancelled: () => _shouldStop || _selectionCancelled,
    );
    await _addSelected([
      for (final row in selected)
        {...row, 'name': ?names[row['uri']] ?? row['name']},
    ]);
  });

  Future<void> selectResolvedCatalog(List<Map<String, Object?>> rows) =>
      _selectionAction(() async {
        _requireJournal();
        await _addSelected(rows);
      });

  Future<void> _addSelected(List<Object?> selected) async {
    if (_disposed) return;
    if (selected.any((row) => row is! Map || row['uri'] is! String)) {
      throw const FormatException(
        'Android вернул некорректный список файлов. Выберите файлы заново.',
      );
    }
    final seen = <String>{};
    final pending = selected
        .where(
          (row) =>
              row is Map &&
              row['uri'] is String &&
              seen.add(row['uri'] as String),
        )
        .map(_selectedItem)
        .toList();
    _selectionIds.addAll(pending.map((item) => item.id));
    await _recordAll(pending);
    for (final item in pending) {
      if (_disposed || _selectionCancelled) break;
      if (item.data['resolveError'] case final String message) {
        await _record(
          item.transition(LocalPhase.failed, {
            'failedAt': 'checking',
            'error': message,
            'errorCode': item.data['resolveErrorCode'],
          }),
        );
        continue;
      }
      await _fileAction(
        [item],
        () => _stage(item, activate: false),
        recordFailure: true,
      );
    }
  }

  Future<void> cancelSelection() async {
    if (!canCancelSelection) return;
    _selectionCancelled = true;
    final pending = [
      for (final id in _selectionIds)
        if (_items[id] case final item?)
          if (item.phase == LocalPhase.checking ||
              item.phase == LocalPhase.ready)
            item.transition(LocalPhase.cancelled),
    ];
    final active = pending
        .where((item) => _fileActions.contains(item.id))
        .toList();
    // Journal first; cancellation never affects the active FIFO head.
    var durable = false;
    try {
      await _recordAll(pending, release: false);
      durable = true;
      for (final item in active) {
        await _channel.invokeMethod<void>('cancel', {'id': item.id});
      }
    } on Object catch (failure) {
      if (!durable) _selectionCancelled = false;
      error = _failureText(failure);
    }
    _notify();
  }

  static LocalItem _selectedItem(Object? row) {
    final source = (row! as Map).cast<String, Object?>();
    return LocalItem({
      'id': _newId(),
      'phase': LocalPhase.checking.name,
      'uri': source['uri'],
      'name': source['name'] is String ? source['name'] : 'Файл недоступен',
      'mime': source['mime'],
      'sourceBytes': source['bytes'],
      'modified': source['modified'],
      if (source['error'] is String) 'resolveError': source['error'],
      if (source['errorCode'] is String)
        'resolveErrorCode': source['errorCode'],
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
    Map<String, String> colorConversions = const {},
    required bool keepPhotoMetadata,
    bool keepVideoMetadata = true,
    bool copyBeforeCompression = false,
    bool waitForCompletion = true,
    bool onComputer = false,
    GalleryDestination photoDestination = GalleryDestination.photos,
    GalleryDestination videoDestination = GalleryDestination.videos,
  }) async {
    if (!canEnqueue) return;
    _startingBatch = true;
    if (!_queueRunning) {
      _stopRequested = false;
      _backgroundReason = null;
    }
    error = null;
    _notify();
    var appended = false;
    try {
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
      if (ready.any(itemBusy)) {
        throw StateError(
          'Дождитесь проверки выбранного файла. Остальная очередь продолжает работать.',
        );
      }
      _startingIds.addAll(ready.map((item) => item.id));
      final rejected = <String, LocalItem>{};
      final peerKey = onComputer ? _key(peer!) : null;
      Map<String, Object?> settingsFor(LocalItem item) => {
        'queueConfigured': true,
        'compact': item.mime == 'image/jpeg' ? photoCompact : videoCompact,
        'keepPhotoMetadata': item.mime == 'image/jpeg' && keepPhotoMetadata,
        'keepVideoMetadata': item.mime == 'video/mp4' && keepVideoMetadata,
        'colorConversion': ?colorConversions[item.id],
        'copyBeforeCompression': copyBeforeCompression,
        'preparationPlanned': item.data['sourceMode'] == 'pending',
        'destination':
            (item.mime == 'image/jpeg' ? photoDestination : videoDestination)
                .toJson(),
        'peerKey': ?peerKey,
      };
      void reject(LocalItem item, String message, String code) {
        rejected[item.id] = item.transition(LocalPhase.failed, {
          ...settingsFor(item),
          'failedAt': 'preflight',
          'error': message,
          'errorCode': diagnosticReason(code),
        });
      }

      for (final item in ready.where(
        (item) => item.data['requiresWorkingCopy'] == true,
      )) {
        reject(
          item,
          'Для этого источника требуется рабочая копия. Подтвердите её отдельно в параметрах файла.',
          'working_copy_required',
        );
      }
      ready.removeWhere((item) => rejected.containsKey(item.id));
      if (onComputer) {
        for (final item in ready.where(
          (item) =>
              item.mime == 'image/jpeg' ? keepPhotoMetadata : keepVideoMetadata,
        )) {
          reject(
            item,
            'Профиль ПК пока не сохраняет дату съёмки и GPS. Выберите телефон или явно отключите сохранение метаданных для этого файла.',
            'metadata_unsupported',
          );
        }
        ready.removeWhere((item) => rejected.containsKey(item.id));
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
            await _channel.invokeMethod<void>('checkLocalVideo', {
              'id': item.id,
              'colorConversion': ?colorConversions[item.id],
            });
          } on PlatformException catch (failure) {
            if (_shouldStop) return;
            reject(
              item,
              failure.message ?? 'Не удалось проверить кодер для этого файла. Повторите проверку.',
              failure.code,
            );
          }
          if (_shouldStop) return;
        }
      }
      if (onComputer && ready.isNotEmpty) {
        final client = CompanionClient(peer!);
        _batchPreflightConnection = client;
        try {
          final capabilities = await client.capabilities();
          if (_shouldStop) return;
          _rememberRemoteProfile(peer, capabilities);
          for (final item in ready) {
            final source = item.sourceMedia;
            if ((source?.text('container') ?? 'MP4') != 'MP4' ||
                source?.text('colorConversion') != null) {
              reject(
                item,
                'Компьютерный маршрут принимает обычный SDR MP4. Обработайте этот файл на телефоне.',
                'unsupported_media',
              );
              continue;
            }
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
                videoTargetKbps: item.videoTarget(
                  compact: videoCompact,
                  onComputer: true,
                ),
              );
            } on CompanionError catch (failure) {
              reject(item, _remoteMessage(failure), failure.code);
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
          _batchPreflightConnection = null;
        }
      }
      if (_shouldStop) return;
      var order = items.fold<int>(
        0,
        (max, item) => (item.data['queueOrder'] as int? ?? 0) > max
            ? item.data['queueOrder'] as int
            : max,
      );
      final ordered = [
        for (final item in ready)
          if (!rejected.containsKey(item.id))
            item.transition(LocalPhase.queued, {
              ...settingsFor(item),
              'queueOrder': ++order,
              'retryPending': false,
              if (onComputer && item.mime == 'video/mp4')
                'videoTargetKbps': item.videoTarget(
                  compact: videoCompact,
                  onComputer: true,
                ),
            }),
      ];
      await _recordAll([...rejected.values, ...ordered]);
      if (ordered.isEmpty) return;
      if (!_queueRunning && _queueIds.isEmpty && _queuePump == null) {
        _sessionIds.clear();
      }
      _sessionIds.addAll(ordered.map((job) => job.id));
      _queueIds.addAll(ordered.map((job) => job.id));
      appended = true;
    } on Object catch (failure) {
      if (!_shouldStop) error = _failureText(failure);
    } finally {
      _startingBatch = false;
      _startingIds.clear();
      _notify();
    }
    if (!appended) return;
    _ensureQueuePump();
    if (waitForCompletion) {
      while (_queuePump != null) {
        await _queuePump;
      }
    }
  }

  Future<void> resume() => _perform(() async {
    _queuePaused = false;
    final pending =
        items.where((item) => item.interrupted || item.receiptPending).toList()
          ..sort(
            (a, b) => (a.data['queueOrder'] as int? ?? 0).compareTo(
              b.data['queueOrder'] as int? ?? 0,
            ),
          );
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
          if (item.phase == LocalPhase.queued &&
              item.data['retryPending'] == true) {
            await _work(item, () => _retryFailed(item));
          } else if (item.phase == LocalPhase.publishing) {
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

  Future<void> retry(
    LocalItem item, {
    bool waitForCompletion = true,
    bool discardMetadata = false,
  }) async {
    final job = _items[item.id];
    if (job == null ||
        job.phase != LocalPhase.failed ||
        job.needsSourceSelection ||
        itemBusy(job)) {
      return;
    }
    if (job.selectionFailure) {
      await _fileAction(
        [job],
        () => _stage(job, activate: false),
        recordFailure: true,
      );
      return;
    }
    if (!canEnqueue) return;
    _startingBatch = true;
    _startingIds.add(job.id);
    var appended = false;
    try {
      if (!_queueRunning) {
        _stopRequested = false;
        _backgroundReason = null;
      }
      final order = items.fold<int>(
        0,
        (max, row) => (row.data['queueOrder'] as int? ?? 0) > max
            ? row.data['queueOrder'] as int
            : max,
      );
      final queued = job.transition(LocalPhase.queued, {
        'retryPending': true,
        'retryErrorCode': job.data['errorCode'],
        'queueOrder': order + 1,
        if (discardMetadata &&
            const {
              'metadata_access',
              'metadata_changed',
              'metadata_unsupported',
            }.contains(job.data['errorCode'])) ...{
          if (job.mime == 'video/mp4') 'keepVideoMetadata': false,
          if (job.mime == 'image/jpeg') 'keepPhotoMetadata': false,
          'metadataDecision': 'explicit-discard',
        },
      });
      await _record(queued);
      _queueIds.add(job.id);
      _sessionIds.add(job.id);
      appended = true;
    } on Object catch (failure) {
      error = _failureText(failure);
    } finally {
      _startingBatch = false;
      _startingIds.remove(job.id);
      _notify();
    }
    if (!appended) return;
    _ensureQueuePump();
    if (waitForCompletion) {
      while (_queuePump != null) {
        await _queuePump;
      }
    }
  }

  Future<void> _retryFailed(LocalItem job) async {
    if (!job.remote &&
        job.mime == 'video/mp4' &&
        job.data['failedAt'] == 'preflight') {
      await _channel.invokeMethod<void>('checkLocalVideo', {
        'id': job.id,
        'colorConversion': ?job.colorConversion,
      });
    }
    if (job.data['publicationInvalid'] == true) {
      await _retryInvalidPublication(job);
    } else if (job.data['resultSha256'] != null &&
        job.data['failedAt'] == 'publishing') {
      await _publish(job);
    } else if (job.remote) {
      if (const {
        'result_corrupt',
        'video_audio_changed',
      }.contains(job.data['retryErrorCode'])) {
        await _cancelDamagedAttempt(job);
      }
      if (_shouldStop) return;
      await _remote(job.transition(LocalPhase.queued, {'attempt': null}));
    } else if (job.data['sourceSha256'] != null ||
        job.data['queueConfigured'] == true) {
      await _encode(job);
    } else {
      await _stage(job);
    }
  }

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
          'keepVideoMetadata': !item.remote && item.keepVideoMetadata,
          'colorConversion': ?item.colorConversion,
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

  Future<void> exclude(LocalItem item) => _fileAction([item], () async {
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

  Future<void> cancelItem(LocalItem item) async {
    final current = _items[item.id];
    if (current != null &&
        current.phase == LocalPhase.queued &&
        current.attempt == item.attempt &&
        !itemBusy(current)) {
      final index = _queueIds.indexOf(item.id);
      await _fileAction([item], () async {
        _queueIds.remove(item.id);
        final cancelled = _cancelQueuedItem(current);
        try {
          await _record(cancelled);
        } catch (_) {
          if (index >= 0) {
            _queueIds.insert(index.clamp(0, _queueIds.length), item.id);
          }
          rethrow;
        }
        if (cancelled.phase == LocalPhase.cancelPending) {
          await _finishRemoteCancellation(cancelled);
        }
      });
      return;
    }
    await _perform(() async {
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
  }

  LocalItem _cancelQueuedItem(LocalItem item) => item.transition(
    item.remote && item.attempt != null
        ? LocalPhase.cancelPending
        : LocalPhase.cancelled,
  );

  Future<void> cancel() async {
    final active = _active ?? _items[_dispatchingId];
    if (active == null || _shouldStop) return;
    _stopRequested = true;
    final publishing = active.phase == LocalPhase.publishing;
    final hasRemoteAttempt =
        active.canCancelItem && active.remote && active.attempt != null;
    final intent = _writeJournal(() async {
      final current = _items[active.id] ?? active;
      final changes = [
        if (active.canCancelItem && current.canCancelItem)
          current.transition(LocalPhase.cancelPending),
        for (final item in _items.values)
          if (item.id != active.id &&
              (item.phase == LocalPhase.queued ||
                  item.phase == LocalPhase.checking && item.attempt == null))
            _cancelQueuedItem(item),
      ];
      if (changes.isNotEmpty) await _appendRecords(changes);
      return changes;
    });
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
      _queueIds.clear();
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
      _batchPreflightConnection?.close();
    }
  }

  Future<void> open(LocalItem item, {required bool original}) =>
      _fileAction([item], () async {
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

  Future<List<ViewerSource>> viewerSources(
    LocalItem item, {
    bool original = true,
    bool copy = false,
  }) async {
    final result = <ViewerSource>[];
    await _fileAction([item], () async {
      final current = _items[item.id];
      if (current == null || current.mime == null) return;
      if (original) {
        final snapshot =
            current.phase != LocalPhase.saved &&
                current.data['usesWorkingCopy'] == true
            ? current.data['sourcePreviewUri'] as String?
            : null;
        result.add(
          ViewerSource(
            uri: snapshot ?? current.uri,
            mime: current.mime!,
            label: snapshot == null ? 'Оригинал' : 'Рабочая копия',
            sha256: current.sourceSha256,
            external: snapshot == null
                ? () => open(current, original: true)
                : null,
          ),
        );
      }
      if (copy) {
        final uri = await _resultUri(current);
        if (uri != null) {
          result.add(
            ViewerSource(
              uri: uri,
              mime: current.mime!,
              label: 'Копия',
              sha256: current.data['resultSha256'] as String?,
              external: () => open(current, original: false),
            ),
          );
        }
      }
    });
    return result;
  }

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
    await _fileAction([item], () async {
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

  void _ensureQueuePump() {
    if (_queuePump != null ||
        _queueIds.isEmpty ||
        _shouldStop ||
        _queuePaused ||
        busy ||
        _startingBatch ||
        _selecting) {
      return;
    }
    final future = _perform(() async {
      _queueRunning = true;
      try {
        final pending = _queueIds
            .map((id) => _items[id])
            .whereType<LocalItem>();
        await _foreground(
          local: pending.any((job) => !job.remote),
          remote: pending.any((job) => job.remote),
          _runQueue,
        );
      } finally {
        _queueRunning = false;
      }
    });
    _queuePump = future;
    void finished() {
      if (identical(_queuePump, future)) _queuePump = null;
      if (!_shouldStop && !_queuePaused) _ensureQueuePump();
    }

    unawaited(
      future.then<void>(
        (_) => finished(),
        onError: (Object _, StackTrace _) => finished(),
      ),
    );
  }

  Future<void> _runQueue() async {
    while (_queueIds.isNotEmpty && !_shouldStop) {
      final id = _queueIds.removeAt(0);
      final item = _items[id];
      if (item == null || item.phase != LocalPhase.queued) continue;
      _dispatchingId = id;
      try {
        if ((item.remote && !_foregroundRemote) ||
            (!item.remote && !_foregroundLocal)) {
          final promoted = await _channel.invokeMethod<bool>(
            'extendForegroundWork',
            {'local': !item.remote, 'remote': item.remote},
          );
          _foregroundLocal |= !item.remote;
          _foregroundRemote |= item.remote;
          if (promoted != true) {
            error = 'Фоновая работа недоступна. Оставьте очередь открытой.';
          }
        }
        if (_shouldStop) return;
        if (item.data['retryPending'] == true) {
          await _work(item, () => _retryFailed(item));
        } else if (item.remote) {
          await _work(item, () => _remote(item));
        } else {
          await _work(item, () => _encode(item));
        }
      } on Object {
        _queuePaused = true;
        _queueIds.insert(0, id);
        rethrow;
      } finally {
        _dispatchingId = null;
      }
    }
  }

  Future<void> _stage(LocalItem item, {bool activate = true}) async {
    final job = item.transition(LocalPhase.checking);
    if (activate) _active = job;
    await _record(job);
    if (_disposed || (activate && _shouldStop)) return;
    final light = item.sourceSha256 == null;
    final details = await _call(light ? 'prepareMetadata' : 'stage', {
      'id': item.id,
      'uri': item.uri,
    });
    if (_disposed ||
        _items[item.id]?.phase == LocalPhase.cancelled ||
        (activate && _shouldStop)) {
      return;
    }
    await _record(
      job.transition(LocalPhase.ready, {
        'mime': details['mime'],
        'sourceBytes': details['bytes'],
        'sourceSha256': details['sha256'],
        'sourceMode': light ? 'pending' : 'copy',
        'sourcePrepared': !light,
        'sourceKey': details['sourceKey'],
        'sourceRevision': details['sourceRevision'],
        'requiresWorkingCopy': details['requiresWorkingCopy'] == true,
        'usesWorkingCopy': details['usesWorkingCopy'] == true,
        'sourcePreviewUri': details['sourcePreviewUri'],
        'plannedVideoKbps': details['plannedVideoKbps'],
        'sourceTimings': details['timings'],
        'trashSource': details['trashSource'],
        'sourceMedia': MediaFacts.capture(details['media']),
        'width': details['width'],
        'height': details['height'],
        'hasAudio': details['hasAudio'],
      }),
    );
  }

  Future<void> _encode(LocalItem item) async {
    item = await _prepareInput(item);
    if (_shouldStop || _items[item.id]?.phase == LocalPhase.cancelled) return;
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
      'codecBackend': null,
      'softwareFallback': false,
      'resultSha256': null,
      'outputBytes': null,
    });
    _active = job;
    await _record(job);
    if (_shouldStop) return;
    progress = null;
    final details = await _timed(
      job,
      'compress',
      () => _call('encode', {
        'id': job.id,
        'attempt': attempt,
        'sourceSha256': job.data['sourceSha256'],
        'compact': job.compact,
        'keepPhotoMetadata': job.keepPhotoMetadata,
        'keepVideoMetadata': job.keepVideoMetadata,
        'colorConversion': ?job.colorConversion,
      }),
    );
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
        'captureMetadataVerified': details['captureMetadataVerified'],
        'codecBackend': details['codecBackend'],
        'softwareFallback': details['softwareFallback'] == true,
        if (details['avcFallback'] == true) 'avcFallback': true,
      },
    );
    if (_shouldStop) return;
    if (verified.phase == LocalPhase.publishing) {
      await _publish(verified);
    } else {
      await _record(verified);
    }
  }

  Future<LocalItem> _prepareInput(LocalItem item, {bool? copy}) async {
    if (item.data['sourceMode'] != 'pending' && copy != true) return item;
    final details = await _timed(
      item,
      'prepare',
      () => _call('prepareUse', {
        'id': item.id,
        'copy': copy ?? item.data['copyBeforeCompression'] == true,
        'preserveMetadata': item.mime == 'image/jpeg'
            ? item.keepPhotoMetadata
            : item.keepVideoMetadata,
      }),
    );
    if (_disposed || _items[item.id]?.phase == LocalPhase.cancelled) {
      return _items[item.id] ?? item;
    }
    final prepared = LocalItem({
      ...item.data,
      'sourceSha256': details['sha256'],
      'sourceBytes': details['bytes'],
      'mime': details['mime'],
      'width': details['width'],
      'height': details['height'],
      'hasAudio': details['hasAudio'],
      'sourceMode': details['sourceMode'],
      'sourcePrepared': true,
      'requiresWorkingCopy': false,
      'usesWorkingCopy': details['usesWorkingCopy'] == true,
      'sourcePreviewUri': details['sourcePreviewUri'],
      'sourceMedia': MediaFacts.capture(details['media']),
      'trashSource': details['trashSource'],
      'sourceTimings': details['timings'],
    });
    await _record(prepared);
    return prepared;
  }

  Future<void> prepareWorkingCopy(LocalItem item) => _fileAction(
    [item],
    () async {
      final current = _items[item.id];
      if (current == null || current.phase != LocalPhase.ready) return;
      _copying.add(item.id);
      _copyCancelled.remove(item.id);
      try {
        await _record(
          current.transition(LocalPhase.checking, {
            'checkingKind': 'workingCopy',
          }),
        );
        await _foreground(
          () async {
            if (_copyCancelled.contains(item.id)) {
              throw PlatformException(code: 'cancelled');
            }
            final input = await _prepareInput(_items[item.id]!, copy: true);
            await _record(
              input.transition(LocalPhase.ready, {'checkingKind': null}),
            );
          },
          local: true,
          remote: false,
          drainQueue: false,
        );
      } on PlatformException catch (failure) {
        if (failure.code != 'cancelled') rethrow;
        await _record(current.transition(LocalPhase.ready));
      } finally {
        _copying.remove(item.id);
        _copyCancelled.remove(item.id);
        final latest = _items[item.id];
        if (latest?.phase == LocalPhase.checking) {
          await _record(
            latest!.transition(LocalPhase.ready, {'checkingKind': null}),
          );
        }
      }
    },
    recordFailure: true,
    failurePhase: LocalPhase.checking,
  );

  Future<void> cancelWorkingCopy(LocalItem item) async {
    if (!_copying.contains(item.id) || !_copyCancelled.add(item.id)) return;
    try {
      await _channel.invokeMethod<void>('cancel', {'id': item.id});
    } on Object catch (failure) {
      _copyCancelled.remove(item.id);
      error = _failureText(failure);
      _notify();
    }
  }

  Future<void> reconfigure(LocalItem item) => _fileAction([item], () async {
    final current = _items[item.id];
    if (current?.canReconfigure != true) return;
    if (current!.attempt != null) {
      await _channel.invokeMethod<void>('discard', {
        'id': current.id,
        'attempt': current.attempt,
      });
    }
    await _record(
      current.transition(LocalPhase.ready, {
        'attempt': null,
        'peerKey': null,
        'checkingKind': null,
        'queueConfigured': false,
        'retryPending': false,
        'retryErrorCode': null,
        'failedAt': null,
        'resultSha256': null,
        'outputBytes': null,
      }),
    );
  });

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
            (current?.phase == LocalPhase.queued &&
                current?.data['retryPending'] == true &&
                current?.data['failedAt'] == 'publishing') ||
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
    final result = await _timed(
      job,
      'publish',
      () => _call('publish', {
        ...target,
        'resultSha256': job.data['resultSha256'],
        'publicationUri': uri,
        if (job.data['publicationValidation'] != _publicationValidationRevision)
          'verifyPrepared': {
            'sourceSha256': job.sourceSha256,
            'countFrames': !job.remote,
            'keepPhotoMetadata': !job.remote && job.keepPhotoMetadata,
            'keepVideoMetadata': !job.remote && job.keepVideoMetadata,
            'colorConversion': ?job.colorConversion,
          },
      }),
    );
    final saved = job.transition(LocalPhase.saved, {
      'savedUri': result['uri'],
      'savedName': result['name'],
      'location': result['location'],
      'receiptPending': job.remote,
      'performanceMs': _stepMilliseconds[job.id],
    });
    await _record(saved);
    await _learnPerformance(saved);
    if (saved.remote) await _sendReceipt(saved);
  }

  Future<void> _remote(LocalItem item) async {
    item = await _prepareInput(item);
    if (_shouldStop || _items[item.id]?.phase == LocalPhase.cancelled) return;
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
        if (job.data['videoTargetKbps'] != null)
          'videoTargetKbps': job.data['videoTargetKbps'],
      };
      Map<String, dynamic> status;
      if (recovered != null) {
        status = recovered;
      } else {
        final capabilities = await client.capabilities();
        _rememberRemoteProfile(client.peer, capabilities);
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
        status = await _timed(
          job,
          'upload',
          () => client!.upload(
            attempt,
            File(paths['source'] as String),
            job.sourceBytes!,
            onProgress: _transferProgress,
          ),
        );
        CompanionClient.checkJobIdentity(status, attempt, manifest);
      }
      _checkRemoteStop();
      job = job.transition(LocalPhase.onComputer);
      _active = job;
      await _record(job);
      final computerWatch = Stopwatch()..start();
      _step = 'computer';
      _stepClock
        ..reset()
        ..start();
      _stepFraction = null;
      while (status['state'] == 'queued' || status['state'] == 'encoding') {
        _observeRemotePerformance(client.peer, job, status);
        _checkRemoteStop();
        await Future<void>.delayed(const Duration(seconds: 1));
        _checkRemoteStop();
        status = await client.status(attempt);
        CompanionClient.checkJobIdentity(status, attempt, manifest);
      }
      _observeRemotePerformance(client.peer, job, status);
      _codecPhase = 'validating_output';
      _stepMilliseconds.putIfAbsent(job.id, () => {})['computer'] =
          computerWatch.elapsedMicroseconds / 1000;
      _finishedSteps.add('computer');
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
        await _timed(
          job,
          'download',
          () => client!.download(
            attempt,
            scratch,
            bytes,
            digest,
            onProgress: _transferProgress,
            verifyStoredResult: const {
              'result_mismatch',
              'result_length',
              'result_missing',
            }.contains(item.data['errorCode']),
          ),
        );
      }
      _checkRemoteStop();
      final Map<Object?, Object?> details;
      try {
        details = await _timed(
          job,
          'verify',
          () => _call('verifyReturn', {
            ...identifiers,
            'resultSha256': digest,
            'bytes': bytes,
          }),
        );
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
          'captureMetadataVerified': details['captureMetadataVerified'],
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
      await _channel.invokeMethod<void>('closeSource', {'id': job.id});
    }
  }

  void _checkRemoteStop() {
    if (_shouldStop) throw const CompanionError('cancelled');
  }

  Future<void> _cancelRemote(LocalItem job, {bool rejected = false}) async {
    final reject = rejected || job.data['rejected'] == true;
    if (job.attempt == null) {
      await _record(
        job.transition(reject ? LocalPhase.skipped : LocalPhase.cancelled),
      );
      return;
    }
    final pending = job.transition(LocalPhase.cancelPending, {
      'rejected': reject,
    });
    _active = pending;
    if (job.phase != LocalPhase.cancelPending) await _record(pending);
    await _finishRemoteCancellation(pending);
  }

  // A queued retry has no active transfer. Confirm its old attempt without
  // borrowing the active job's connection or progress state.
  Future<void> _finishRemoteCancellation(LocalItem pending) async {
    await _release(pending);
    CompanionClient? client;
    try {
      client = _clientFor(pending);
      await _confirmRemoteCancellation(client, pending.attempt!);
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
    await _record(
      pending.transition(
        pending.data['rejected'] == true
            ? LocalPhase.skipped
            : LocalPhase.cancelled,
      ),
    );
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
    CompanionError(code: 'unsupported_video_target') => 'Обновите спутник Windows: эта версия не подтверждает выбранный целевой видеобитрейт.',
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
    if (item.phase != LocalPhase.checking && item.phase != LocalPhase.ready) {
      _sessionIds.add(item.id);
    }
    _active = item;
    _finishedSteps.clear();
    _step = null;
    _stepFraction = null;
    _stepMilliseconds[item.id] = {};
    _liveProgress.reset();
    _codecMilliseconds = null;
    _remoteProgressAge = null;
    _observedRemoteIdentity = null;
    _liveWasReliable = false;
    _liveFirstReliableAt = null;
    _stepClock.reset();
    _liveClock.reset();
    _codecPhase = null;
    _softwarePass = false;
    _liveTicker?.cancel();
    _liveTicker = null;
    progress = null;
    if (_queueRunning) _startLiveTicker();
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
        _liveTicker?.cancel();
        _liveTicker = null;
        _liveProgress.reset();
        _codecPhase = null;
        _liveClock.stop();
        progress = null;
        _notify();
      }
    }
  }

  Future<void> _foreground(
    Future<void> Function() action, {
    required bool local,
    required bool remote,
    bool drainQueue = true,
  }) async {
    final ownsQueue = busy && !_queueRunning;
    if (ownsQueue) _queueRunning = true;
    final first = _foregroundUsers++ == 0;
    _foregroundActive = true;
    if (first) {
      _foregroundLocal = local;
      _foregroundRemote = remote;
    } else {
      _foregroundLocal |= local;
      _foregroundRemote |= remote;
    }
    try {
      final promoted = await _channel.invokeMethod<bool>(
        first ? 'beginForegroundWork' : 'extendForegroundWork',
        {'local': local, 'remote': remote},
      );
      if (_shouldStop) return;
      if (promoted != true) {
        error = 'Фоновая работа недоступна. Оставьте очередь открытой.';
        _notify();
      }
      await action();
      if (drainQueue && !_shouldStop) await _runQueue();
    } finally {
      try {
        if (--_foregroundUsers == 0) {
          await _channel.invokeMethod<void>('endForegroundWork');
        }
      } finally {
        _foregroundActive = _foregroundUsers > 0;
        if (ownsQueue) _queueRunning = false;
      }
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (busy || _disposed || _startingBatch || _selecting) return;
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
            } else if (current.phase == LocalPhase.cancelPending) {
              if (current.remote) {
                // The active transfer normally confirms its own cancellation.
                // A stopped dispatch or a queued retry may still need it here.
                if (current.data['errorCode'] == null) {
                  await _finishRemoteCancellation(current);
                }
              } else {
                await _record(current.transition(LocalPhase.cancelled));
              }
            }
          }
        } on Object {
          error = 'Не удалось записать отмену. Проверьте свободное место.';
        }
        _cancelIntent = null;
      }
      busy = false;
      _notify();
      if (!_shouldStop && !_queuePaused) _ensureQueuePump();
    }
  }

  static String _failureText(Object failure) => switch (failure) {
    PlatformException(:final message) => message ?? 'Операция недоступна',
    FileSystemException() =>
      'Журнал заданий недоступен. Проверьте место и повторите.',
    StateError(:final message) => message,
    _ => 'Не удалось выполнить действие',
  };

  Future<void> _selectionAction(Future<void> Function() action) async {
    if (!canSelect) return;
    _selecting = true;
    if (!_queueRunning) {
      _stopRequested = false;
      _backgroundReason = null;
    }
    _selectionCancelled = false;
    _selectionIds.clear();
    error = null;
    _notify();
    try {
      await action();
    } on Object catch (failure) {
      error = _failureText(failure);
    } finally {
      for (final id in _selectionIds) {
        final item = _items[id];
        if (item?.phase == LocalPhase.cancelled) await _release(item!);
      }
      _selectionIds.clear();
      _selecting = false;
      _notify();
      _ensureQueuePump();
    }
  }

  Future<void> _fileAction(
    List<LocalItem> rows,
    Future<void> Function() action, {
    bool recordFailure = false,
    LocalPhase? failurePhase,
  }) async {
    if (_disposed || rows.any(itemBusy) || (busy && !_queueRunning)) return;
    final ids = rows.map((row) => row.id).toSet();
    _fileActions.addAll(ids);
    _notify();
    try {
      await action();
    } on Object catch (failure) {
      if (failure is PlatformException &&
          failure.code == 'cancelled' &&
          ids.every((id) => _items[id]?.phase == LocalPhase.cancelled)) {
        return;
      }
      if (recordFailure &&
          (failure is! PlatformException || _journal == null)) {
        rethrow;
      }
      final message = _failureText(failure);
      if (!recordFailure) error = message;
      if (recordFailure) {
        for (final id in ids) {
          final current = _items[id];
          if (current == null || current.phase == LocalPhase.cancelled) {
            continue;
          }
          await _record(
            current.transition(LocalPhase.failed, {
              'failedAt': failurePhase?.name ?? current.phase.name,
              'error': message,
              if (failure is PlatformException)
                'errorCode': diagnosticReason(failure.code),
            }),
          );
        }
      }
    } finally {
      _fileActions.removeAll(ids);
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
    await _writeJournal(() => _appendRecords(changes));
    if (release) {
      for (final item in changes.where((item) => item.canRelease)) {
        await _release(item);
      }
    }
  }

  Future<T> _writeJournal<T>(Future<T> Function() action) {
    final write = _journalTail.then((_) => action());
    _journalTail = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> _appendRecords(List<LocalItem> changes) async {
    changes = [
      for (final item in changes)
        if (item.phase == LocalPhase.saved)
          LocalItem({
            ...item.data,
            'completedOrder':
                _items[item.id]?.phase == LocalPhase.saved &&
                    _items[item.id]?.attempt == item.attempt
                ? _items[item.id]?.data['completedOrder'] as int? ??
                      _legacyCompletedOrder[item.id] ??
                      ++_completionSequence
                : ++_completionSequence,
          })
        else
          item,
    ];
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
      _journalHash.add(entry);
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
    _liveTicker?.cancel();
    thumbnails.dispose();
    _connection?.close();
    _batchPreflightConnection?.close();
    unawaited(_progressSubscription.cancel());
    super.dispose();
  }
}
