import 'package:flutter/foundation.dart';

@immutable
class GalleryDestination {
  const GalleryDestination({
    this.volume = 'external_primary',
    required this.parent,
    this.album = 'SmartCompressor',
  });

  static const photos = GalleryDestination(parent: 'Pictures');
  static const videos = GalleryDestination(parent: 'Movies');

  final String volume;
  final String parent;
  final String album;

  String get relative => '$parent/$album/';
  String get volumeLabel =>
      volume == 'external_primary' ? 'Устройство' : 'Накопитель $volume';

  static String? albumError(String value) {
    if (value.isEmpty || value.length > 80) {
      return 'Введите имя альбома от 1 до 80 символов';
    }
    if (value != value.trim() ||
        value.startsWith('.') ||
        value.endsWith('.') ||
        RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*]').hasMatch(value)) {
      return 'Без начальных и конечных пробелов, точек по краям и символов / \\ < > : " | ? *';
    }
    return null;
  }

  void validateFor(String mime) {
    final parents = switch (mime) {
      'image/jpeg' => const {'Pictures', 'DCIM'},
      'video/mp4' => const {'Movies', 'DCIM'},
      _ => throw const FormatException('Unsupported destination media'),
    };
    if (!parents.contains(parent) ||
        !RegExp(r'^[a-z0-9][a-z0-9_-]{0,79}$').hasMatch(volume) ||
        const {'internal', 'external'}.contains(volume) ||
        albumError(album) != null) {
      throw const FormatException('Invalid gallery destination');
    }
  }

  factory GalleryDestination.fromJson(Object? data, {required String mime}) {
    if (data == null) {
      return switch (mime) {
        'image/jpeg' => photos,
        'video/mp4' => videos,
        _ => throw const FormatException('Unsupported destination media'),
      };
    }
    if (data is! Map ||
        data['kind'] != 'gallery' ||
        data['volume'] is! String ||
        data['parent'] is! String ||
        data['album'] is! String) {
      throw const FormatException('Invalid gallery destination');
    }
    final value = GalleryDestination(
      volume: data['volume'] as String,
      parent: data['parent'] as String,
      album: data['album'] as String,
    );
    value.validateFor(mime);
    return value;
  }

  Map<String, String> toJson() => {
    'kind': 'gallery',
    'volume': volume,
    'parent': parent,
    'album': album,
  };
}
