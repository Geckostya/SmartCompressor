import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_limits.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/media_limits.dart';

void main() {
  test(
    'large JPEG and video admission depends on disk, not a file ceiling',
    () {
      final capabilities = <String, dynamic>{
        'media': ['video/mp4', 'image/jpeg'],
        'profiles': ['compact'],
        'photoMetadata': ['strip'],
        'aac': true,
        'maxBytes': maxMediaBytes,
        'outputReserveBytes': mediaOutputReserve,
        'reserveBytes': 32 * mebibyte,
        'available': 20 * 1024 * mebibyte,
      };
      for (final mime in ['image/jpeg', 'video/mp4']) {
        void check(Map<String, dynamic> values) => CompanionClient.checkInput(
          values,
          mime: mime,
          profile: 'compact',
          hasAudio: mime == 'video/mp4',
          bytes: 5 * 1024 * mebibyte,
        );
        check(capabilities);
        expect(
          () => check({...capabilities, 'available': 10 * 1024 * mebibyte}),
          throwsA(
            isA<CompanionError>().having((e) => e.code, 'code', 'no_space'),
          ),
        );
      }
    },
  );

  test('near-int64 admission cannot wrap resource reservations', () {
    expect(addMediaBytes(maxMediaBytes - 1, 4), maxMediaBytes);
    expect(mediaOutputBudget(maxMediaBytes), maxMediaBytes);
    expect(
      () => CompanionClient.checkInput(
        {
          'media': ['video/mp4'],
          'profiles': ['compact'],
          'photoMetadata': ['strip'],
          'maxBytes': maxMediaBytes,
          'outputReserveBytes': 1,
          'reserveBytes': 32 * mebibyte,
          'available': maxMediaBytes,
        },
        mime: 'video/mp4',
        profile: 'compact',
        hasAudio: false,
        bytes: maxMediaBytes - 1,
      ),
      throwsA(isA<CompanionError>().having((e) => e.code, 'code', 'no_space')),
    );
  });

  test('old default quota migrates once; explicit schema-2 quota survives', () {
    final legacy = {
      'schema': 1,
      'root': Directory.systemTemp.absolute.path,
      'storeId': 'a' * 32,
      'quotaBytes': 1024 * mebibyte,
      'reserveBytes': 32 * mebibyte,
      'keepAwake': true,
      'deliveredDays': 7,
    };
    final migrated = CompanionStorageSettings.fromJson(legacy);
    expect(migrated.limits.quotaBytes, 0);
    expect(migrated.toJson()['schema'], 2);
    expect(migrated.keepAwake, isTrue);
    expect(migrated.deliveredDays, 7);
    expect(
      CompanionStorageSettings.fromJson(migrated.toJson()).limits.quotaBytes,
      0,
    );
    expect(
      CompanionStorageSettings.fromJson({...legacy, 'schema': 2})
          .limits
          .quotaBytes,
      1024 * mebibyte,
    );
    expect(
      CompanionStorageSettings.fromJson({
        ...legacy,
        'quotaBytes': 2048 * mebibyte,
      }).limits.quotaBytes,
      2048 * mebibyte,
    );
    const CompanionLimits(quotaBytes: 0, reserveBytes: 0).validate();
  });
}
