import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_client.dart';

void main() {
  final peer = CompanionPeer(
    Uri.parse('https://192.168.1.5:43851'),
    'a' * 64,
    'b' * 43,
  );

  test('updating the endpoint preserves the established credentials', () {
    final changed = peer.withAddress(' 192.168.1.42:43851 ');
    expect(changed.address.host, '192.168.1.42');
    expect(changed.pin, peer.pin);
    expect(changed.token, peer.token);
    expect(peer.address.host, '192.168.1.5');
    for (final address in [
      '1.1.1.1:443',
      '192.168.1.42',
      '192.168.1.42:443/jobs',
      'other@192.168.1.42:443',
    ]) {
      expect(() => peer.withAddress(address), throwsFormatException);
    }
  });

  group('computer route preflight', () {
    final supported = <String, dynamic>{
      'media': ['image/jpeg', 'video/mp4'],
      'profiles': ['quality', 'compact'],
      'photoMetadata': ['strip'],
      'aac': true,
      'maxBytes': 256,
      'available': 512,
      'reserveBytes': 32,
      'quotaAvailable': 512,
    };

    void check(
      Map<String, dynamic> changes, {
      bool hasAudio = true,
      String? videoCodec,
      String? audioCodec,
    }) {
      CompanionClient.checkInput(
        {...supported, ...changes},
        mime: 'video/mp4',
        profile: 'quality',
        hasAudio: hasAudio,
        bytes: 100,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
      );
    }

    Matcher error(String code) =>
        throwsA(isA<CompanionError>().having((e) => e.code, 'code', code));

    test('rejects unsupported media, profile and audio before transfer', () {
      expect(
        () => check({
          'media': ['image/jpeg'],
        }),
        error('codec_unavailable'),
      );
      expect(
        () => check({
          'profiles': ['compact'],
        }),
        error('unsupported_profile'),
      );
      expect(() => check({'aac': false}), error('codec_unavailable'));
      check({'aac': false}, hasAudio: false);
      check({'aac': null}); // Legacy v1 advertised AAC as part of MP4.
    });

    test(
      'explicit video target requires a peer that honors the bitrate plan',
      () {
        void target(Map<String, dynamic> capabilities) =>
            CompanionClient.checkInput(
              capabilities,
              mime: 'video/mp4',
              profile: 'quality',
              hasAudio: true,
              bytes: 100,
              videoTargetKbps: 2400,
            );
        expect(() => target(supported), error('unsupported_video_target'));
        target({...supported, 'videoTargetKbps': true});
      },
    );

    test('HEVC needs explicit input codec support before transfer', () {
      expect(
        () => check({}, videoCodec: 'video/hevc'),
        error('codec_unavailable'),
      );
      expect(
        () => check({
          'inputVideoCodecs': ['video/avc'],
        }, videoCodec: 'video/hevc'),
        error('codec_unavailable'),
      );
      check({
        'inputVideoCodecs': ['video/avc', 'video/hevc'],
      }, videoCodec: 'video/hevc');
      check({}, videoCodec: 'video/avc');
      expect(
        () => check({'inputVideoCodecs': 'video/hevc'}),
        error('invalid_response'),
      );
      expect(
        () => check({
          'inputVideoCodecs': [42],
        }),
        error('invalid_response'),
      );
    });

    test('MP3 audio needs explicit support and is never treated as AAC', () {
      expect(
        () => check({}, audioCodec: 'audio/mpeg'),
        error('codec_unavailable'),
      );
      check({
        'inputAudioCodecs': ['audio/mp4a-latm', 'audio/mpeg'],
      }, audioCodec: 'audio/mpeg');
      check({}, audioCodec: 'audio/mp4a-latm');
      expect(
        () => check({
          'inputAudioCodecs': [false],
        }),
        error('invalid_response'),
      );
    });

    test(
      'uses input plus output and reserve without treating quota as disk space',
      () {
        expect(() => check({'available': 387}), error('no_space'));
        expect(() => check({'quotaAvailable': 355}), error('companion_quota'));
        expect(() => check({'maxBytes': 99}), error('file_limit'));
        expect(() => check({'reserveBytes': '32'}), error('invalid_response'));
        check({'available': 388, 'quotaAvailable': 356});
      },
    );
  });

  group('computer job identity', () {
    final id = 'a' * 32;
    final manifest = <String, dynamic>{
      'item': 'b' * 32,
      'attempt': id,
      'sha256': 'c' * 64,
      'bytes': 100,
      'mime': 'video/mp4',
      'profile': 'quality',
      'hasAudio': true,
    };
    final accepted = {...manifest, 'id': id, 'state': 'awaiting_input'};
    final identityError = throwsA(
      isA<CompanionError>().having((e) => e.code, 'code', 'result_identity'),
    );

    test('rejects conflicting manifest fields before upload', () {
      CompanionClient.checkJobIdentity(accepted, id, manifest);
      final substitutions = {
        'id': 'd' * 32,
        'item': 'd' * 32,
        'attempt': 'd' * 32,
        'sha256': 'd' * 64,
        'bytes': 101,
        'mime': 'image/jpeg',
        'profile': 'compact',
        'hasAudio': false,
      };
      for (final entry in substitutions.entries) {
        expect(
          () => CompanionClient.checkJobIdentity(
            {...accepted, entry.key: entry.value},
            id,
            manifest,
          ),
          identityError,
          reason: entry.key,
        );
      }
    });

    test('accepts legacy audio omission and a matching early cancellation', () {
      final legacy = Map<String, dynamic>.of(accepted)..remove('hasAudio');
      CompanionClient.checkJobIdentity(legacy, id, manifest);
      final cancellation = {'id': id, 'state': 'cancelled', 'bytes': 0};
      CompanionClient.checkJobIdentity(cancellation, id, manifest);
      expect(
        () => CompanionClient.checkJobIdentity(
          {...cancellation, 'id': 'd' * 32},
          id,
          manifest,
        ),
        identityError,
      );
    });

    test('requested video bitrate is part of the returned job identity', () {
      final requested = {...manifest, 'videoTargetKbps': 2400};
      CompanionClient.checkJobIdentity(
        {...accepted, 'videoTargetKbps': 2400},
        id,
        requested,
      );
      expect(
        () => CompanionClient.checkJobIdentity(accepted, id, requested),
        identityError,
      );
      expect(
        () => CompanionClient.checkJobIdentity(
          {...accepted, 'videoTargetKbps': 1800},
          id,
          requested,
        ),
        identityError,
      );
    });
  });
}
