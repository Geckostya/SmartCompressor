import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/media_catalog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  LocalItem item(
    String id, {
    String phase = 'saved',
    String? source,
    String? output,
    String uri = 'content://media/external/images/media/1',
  }) => LocalItem({
    'id': id,
    'uri': uri,
    'name': 'same.jpg',
    'phase': phase,
    'attempt': 'attempt',
    'sourceSha256': source,
    'resultSha256': output,
    'savedUri': 'content://media/external/images/media/2',
  });
  test('history never claims a saved result for pending publication', () {
    for (final phase in [
      'review',
      'publishing',
      'waiting',
      'failed',
      'onComputer',
    ]) {
      expect(catalogHistory([item('old', phase: phase)]), isEmpty);
    }
  });
  test(
    'catalog association uses exact URI or explicit provider alias only',
    () {
      final history = catalogHistory([item('old')]);
      expect(
        historyForMedia(
          const MediaEntry(
            uri: 'content://other/1',
            name: 'same.jpg',
            mime: 'image/jpeg',
          ),
          history,
        ),
        isNull,
      );
      expect(
        historyForMedia(
          const MediaEntry(
            uri: 'content://other/1',
            name: 'new.jpg',
            mime: 'image/jpeg',
            aliases: ['content://media/external/images/media/1'],
          ),
          history,
        )?.label,
        'Есть запись о сжатии',
      );
      expect(history.values.first.detail, contains('могло'));
    },
  );
  test('verified source and output have distinct hash-based meanings', () {
    final source = 'a' * 64;
    final output = 'b' * 64;
    final saved = item('old', source: source, output: output);
    expect(
      verifiedCompressionHistory(item('new', source: source), [saved]),
      contains('содержимое совпало'),
    );
    expect(
      verifiedCompressionHistory(item('new', source: output), [saved]),
      contains('ранее созданная копия'),
    );
    expect(
      verifiedCompressionHistory(item('new', source: 'c' * 64), [saved]),
      isNull,
    );
    expect(
      verifiedCompressionHistory(item('new', source: source), [
        item('old', phase: 'publishing', source: source),
      ]),
      isNull,
    );
    expect(verifiedCompressionHistory(saved, [saved]), isNull);
    expect(verifiedCompressionHistory(item('new', source: source), []), isNull);
  });
  test('partial or one-type access never pretends to be full', () {
    expect(
      const CatalogAccess(images: 'limited', videos: 'limited').limited,
      isTrue,
    );
    expect(
      const CatalogAccess(images: 'full', videos: 'denied').limited,
      isTrue,
    );
    expect(CatalogAccess.fromMap({'images': 'unexpected'}).any, isFalse);
  });
  test('unknown size stays unknown and invalid URI is rejected', () {
    expect(
      MediaEntry.fromMap({
        'uri': 'content://media/x',
        'name': 'x',
        'mime': 'image/jpeg',
        'bytes': -1,
      }).bytes,
      isNull,
    );
    expect(
      () => MediaEntry.fromMap({
        'uri': 'file:///private',
        'name': 'x',
        'mime': 'image/jpeg',
      }),
      throwsFormatException,
    );
  });
  test('resolve refuses partial or substituted selection', () async {
    const channel = MethodChannel('smartcompressor/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => [
        {'uri': 'content://media/wrong'},
      ],
    );
    expect(
      const MediaCatalog().resolve(['content://media/1']),
      throwsFormatException,
    );
    expect(
      const MediaCatalog().resolve(['content://media/1', 'content://media/1']),
      throwsFormatException,
    );
  });
}
