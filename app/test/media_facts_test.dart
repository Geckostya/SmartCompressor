import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/media_facts.dart';

Map<String, Object?> photoFacts({int orientation = 6}) => {
  'schema': 1,
  'mime': 'image/jpeg',
  'width': 400,
  'height': 640,
  'encodedWidth': 640,
  'encodedHeight': 400,
  'exifOrientation': orientation,
  'hasAudio': false,
  'hasDate': true,
  'hasLocation': false,
  'colorSpace': 'srgb',
};

void main() {
  test('measured facts exclude metadata contents, paths and unknown keys', () {
    final raw = {
      ...photoFacts(),
      'path': 'C:/private/photo.jpg',
      'GPSLatitude': '44,8',
      'date': '2026-11-07',
      'token': 'secret',
    };
    final facts = MediaFacts.fromJson(raw);
    expect(facts.values.keys, isNot(contains('path')));
    expect(facts.values.keys, isNot(contains('GPSLatitude')));
    expect(facts.values.keys, isNot(contains('date')));
    expect(facts.values.keys, isNot(contains('token')));
    expect(facts.flag('hasDate'), isTrue);
    expect(() => facts.values['width'] = 1, throwsUnsupportedError);
    expect(
      measuredProperties(facts),
      contains((label: 'Ориентация EXIF', value: '6')),
    );
  });

  test('color conflict is explicit and absent in legacy facts', () {
    expect(MediaFacts.fromJson(photoFacts()).flag('colorTagsConflict'), isNull);
    final measured = MediaFacts.fromJson({
      ...photoFacts(),
      'colorTagsConflict': true,
    });
    expect(measured.flag('colorTagsConflict'), isTrue);
  });

  test('malformed and future facts remain explicitly unavailable', () {
    for (final raw in [
      null,
      {'schema': 2},
      {...photoFacts(), 'width': 0},
      {...photoFacts(), 'hasDate': null},
      {...photoFacts(), 'nominalFrameRate': double.infinity},
      {...photoFacts(), 'rotation': 45},
      {...photoFacts(), 'colorSpace': 'hdr'},
      {...photoFacts(), 'videoDataBitrateBps': -1},
      {...photoFacts(), 'colorTagsConflict': 'yes'},
    ]) {
      expect(MediaFacts.stored(raw), isNull);
      expect(() => MediaFacts.fromJson(raw), throwsFormatException);
    }
    final legacy = LocalItem({
      'id': 'a',
      'phase': 'saved',
      'name': 'old.jpg',
      'uri': 'content://old',
      'mime': 'image/jpeg',
    });
    expect(legacy.sourceMedia, isNull);
    expect(legacy.outputMedia, isNull);
    final wrongKind = LocalItem({
      ...legacy.data,
      'mime': 'video/mp4',
      'outputMedia': photoFacts(),
    });
    expect(wrongKind.outputMedia, isNull);
  });

  test(
    'nominal and average cadence are distinct, audio absence is not guessed',
    () {
      final video = MediaFacts.fromJson({
        'schema': 1,
        'mime': 'video/mp4',
        'width': 640,
        'height': 360,
        'encodedWidth': 640,
        'encodedHeight': 360,
        'rotation': 0,
        'durationMs': 4200,
        'frameCount': 120,
        'nominalFrameRate': 30,
        'videoDataBitrateBps': 1000000,
        'audioDataBitrateBps': 96000,
        'hasAudio': true,
        'audioChannels': 2,
        'audioSampleRate': 48000,
        'hasDate': true,
        'hasLocation': false,
      });
      final rows = measuredProperties(video);
      expect(
        rows,
        contains((label: 'Номинальная частота дорожки', value: '30,00 кадр/с')),
      );
      expect(
        rows,
        contains((
          label: 'Средняя по числу кадров и длительности',
          value: '28,57 кадр/с',
        )),
      );
      expect(rows, contains((label: 'Частота звука', value: '48000 Гц')));
      expect(
        rows,
        contains((
          label: 'Средний битрейт видеоданных',
          value: '1000000 бит/с',
        )),
      );
      expect(
        rows,
        contains((
          label: 'Средний битрейт звуковых данных',
          value: '96000 бит/с',
        )),
      );
      expect(
        rows,
        contains((label: 'Видеобитрейт дорожки', value: 'неизвестно')),
      );
    },
  );
}
