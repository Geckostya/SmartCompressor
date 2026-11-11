import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/local_jobs.dart';

void main() {
  test('old settings and old attempts retain the original destination', () {
    final old = AppPreferences.decode(
      '{"schema":1,"compact":true,"keepPhotoMetadata":false}',
    );
    expect(old.photoDestination.relative, 'Pictures/SmartCompressor/');
    expect(old.videoDestination.relative, 'Movies/SmartCompressor/');
    final saved = LocalItem({
      'id': 'a' * 32,
      'phase': 'publishing',
      'mime': 'image/jpeg',
    });
    expect(saved.destination.toJson(), GalleryDestination.photos.toJson());
    expect(
      () => LocalItem({
        'id': 'b' * 32,
        'phase': 'publishing',
        'mime': 'image/jpeg',
        'destination': null,
      }).destination,
      throwsFormatException,
    );
  });

  test(
    'photo and video targets round-trip independently through preferences',
    () {
      const photo = GalleryDestination(
        volume: '1234-abcd',
        parent: 'DCIM',
        album: 'Фото отпуска 2026',
      );
      const video = GalleryDestination(parent: 'Movies', album: 'Сжатые видео');
      final prefs = AppPreferences(
        photoDestination: photo,
        videoDestination: video,
      );
      final restored = AppPreferences.decode(prefs.encode());
      expect(restored.photoDestination.toJson(), photo.toJson());
      expect(restored.videoDestination.toJson(), video.toJson());
      final profileOnly = restored.copyWith(photoCompact: true);
      expect(profileOnly.photoDestination.toJson(), photo.toJson());
      expect(profileOnly.videoDestination.toJson(), video.toJson());
    },
  );

  test(
    'unsafe albums, aggregate volumes, and wrong media roots are rejected',
    () {
      for (final album in [
        '',
        '.',
        '..',
        '.hidden',
        '../DCIM',
        'A/B',
        r'A\B',
        'A\nB',
        'Альбом ',
        ' Альбом',
        'A.',
        'A:B',
        'a' * 81,
      ]) {
        final value = GalleryDestination(parent: 'Pictures', album: album);
        expect(
          () => value.validateFor('image/jpeg'),
          throwsFormatException,
          reason: album,
        );
      }
      for (final volume in [
        'external',
        'internal',
        '../x',
        'EXTERNAL_PRIMARY',
      ]) {
        expect(
          () => GalleryDestination(
            volume: volume,
            parent: 'Pictures',
          ).validateFor('image/jpeg'),
          throwsFormatException,
        );
      }
      expect(
        () =>
            const GalleryDestination(parent: 'Movies')
                .validateFor('image/jpeg'),
        throwsFormatException,
      );
      expect(
        () => GalleryDestination.fromJson(null, mime: 'application/pdf'),
        throwsFormatException,
      );
    },
  );

  test('a present invalid destination never silently becomes a default', () {
    final valid = jsonDecode(const AppPreferences().encode()) as Map;
    for (final malformed in [
      null,
      'Pictures/Elsewhere',
      {},
      {'kind': 'tree', 'uri': 'content://tree'},
      {...GalleryDestination.photos.toJson(), 'album': '../elsewhere'},
    ]) {
      expect(
        () => AppPreferences.decode(
          jsonEncode({...valid, 'photoDestination': malformed}),
        ),
        throwsFormatException,
      );
    }
  });
}
