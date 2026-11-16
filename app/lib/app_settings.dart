import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'gallery_destination.dart';

/// Defaults for new launches; an already queued item keeps its own snapshot.
@immutable
class AppPreferences {
  const AppPreferences({
    this.photoCompact = false,
    this.videoCompact = false,
    this.keepPhotoMetadata = true,
    this.keepVideoMetadata = true,
    this.copyBeforeCompression = false,
    this.showCompressed = false,
    this.photoDestination = GalleryDestination.photos,
    this.videoDestination = GalleryDestination.videos,
  });

  final bool photoCompact;
  final bool videoCompact;
  final bool keepPhotoMetadata;
  final bool keepVideoMetadata;
  final bool copyBeforeCompression;
  final bool showCompressed;
  final GalleryDestination photoDestination;
  final GalleryDestination videoDestination;

  factory AppPreferences.decode(String text) {
    final data = jsonDecode(text);
    if (data is! Map ||
        !const {1, 2, 3}.contains(data['schema']) ||
        data['keepPhotoMetadata'] is! bool ||
        (data['schema'] == 1 && data['compact'] is! bool) ||
        (data['schema'] != 1 &&
            (data['photoCompact'] is! bool || data['videoCompact'] is! bool)) ||
        (data['schema'] == 3 &&
            (data['keepVideoMetadata'] is! bool ||
                data['copyBeforeCompression'] is! bool ||
                data['showCompressed'] is! bool)) ||
        (data.containsKey('photoDestination') &&
            data['photoDestination'] is! Map) ||
        (data.containsKey('videoDestination') &&
            data['videoDestination'] is! Map)) {
      throw const FormatException('Unsupported app settings');
    }
    final legacy = data['schema'] == 1;
    return AppPreferences(
      photoCompact: (legacy ? data['compact'] : data['photoCompact']) as bool,
      videoCompact: (legacy ? data['compact'] : data['videoCompact']) as bool,
      keepPhotoMetadata: data['keepPhotoMetadata'] as bool,
      // Existing photo false is authoritative, even if it was the old default.
      // Older schemas had no video-preservation or gallery preference to migrate.
      keepVideoMetadata: data['schema'] == 3
          ? data['keepVideoMetadata'] as bool
          : true,
      copyBeforeCompression: data['schema'] == 3
          ? data['copyBeforeCompression'] as bool
          : false,
      showCompressed: data['schema'] == 3
          ? data['showCompressed'] as bool
          : false,
      photoDestination: GalleryDestination.fromJson(
        data['photoDestination'],
        mime: 'image/jpeg',
      ),
      videoDestination: GalleryDestination.fromJson(
        data['videoDestination'],
        mime: 'video/mp4',
      ),
    );
  }

  String encode() {
    photoDestination.validateFor('image/jpeg');
    videoDestination.validateFor('video/mp4');
    return jsonEncode({
      'schema': 3,
      'photoCompact': photoCompact,
      'videoCompact': videoCompact,
      'keepPhotoMetadata': keepPhotoMetadata,
      'keepVideoMetadata': keepVideoMetadata,
      'copyBeforeCompression': copyBeforeCompression,
      'showCompressed': showCompressed,
      'photoDestination': photoDestination.toJson(),
      'videoDestination': videoDestination.toJson(),
    });
  }

  AppPreferences copyWith({
    bool? photoCompact,
    bool? videoCompact,
    bool? keepPhotoMetadata,
    bool? keepVideoMetadata,
    bool? copyBeforeCompression,
    bool? showCompressed,
    GalleryDestination? photoDestination,
    GalleryDestination? videoDestination,
  }) => AppPreferences(
    photoCompact: photoCompact ?? this.photoCompact,
    videoCompact: videoCompact ?? this.videoCompact,
    keepPhotoMetadata: keepPhotoMetadata ?? this.keepPhotoMetadata,
    keepVideoMetadata: keepVideoMetadata ?? this.keepVideoMetadata,
    copyBeforeCompression: copyBeforeCompression ?? this.copyBeforeCompression,
    showCompressed: showCompressed ?? this.showCompressed,
    photoDestination: photoDestination ?? this.photoDestination,
    videoDestination: videoDestination ?? this.videoDestination,
  );
}

class AppSettings extends ChangeNotifier {
  static const channel = MethodChannel('smartcompressor/media');

  AppPreferences value = const AppPreferences();
  bool ready = false;
  bool working = false;
  String? error;
  bool _disposed = false;

  bool get canEdit => ready && !working;

  Future<void> initialize() async {
    if (working || _disposed) return;
    working = true;
    ready = false;
    error = null;
    _notify();
    try {
      final text = await channel.invokeMethod<String>('readPreferences');
      final restored = text == null
          ? const AppPreferences()
          : AppPreferences.decode(text);
      if (!_disposed) {
        value = restored;
        ready = true;
      }
    } on Object {
      error = 'Настройки не прочитаны. Повторите чтение или подтвердите сброс.';
    } finally {
      working = false;
      _notify();
    }
  }

  Future<bool> save(AppPreferences next, {bool reset = false}) async {
    if (_disposed || working || (!ready && !reset)) return false;
    working = true;
    error = null;
    _notify();
    try {
      await channel.invokeMethod<void>('writePreferences', {
        'value': next.encode(),
      });
      if (!_disposed) {
        value = next;
        ready = true;
      }
      return true;
    } on Object {
      error = 'Сохранение настроек не подтверждено. Повторите.';
      return false;
    } finally {
      working = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
