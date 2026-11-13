import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_server.dart';
import 'package:smart_compressor/sha256.dart';

import 'support/color_video_fixture.dart';

/// Explicit opt-in, disposable emulator/temporary Windows storage only.
/// A valid one-second AVC with a large MP4 free box tests large byte paths;
/// it does not certify long/high-bitrate hardware encoding or 4 GiB media.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_LARGE_MEDIA');
  const media = MethodChannel('smartcompressor/media');
  const sourceBytes = 300 * 1024 * 1024;

  Future<File> fixture(String path) async {
    final file = File(path);
    final handle = await file.open(mode: FileMode.write);
    try {
      final clip = base64Decode(consistentVideoBase64);
      // Explicit BT.709 container tags for this throughput fixture. The
      // dedicated color suite retains unspecified/conflicting-tag coverage.
      final marker = ascii.encode('colrnclx');
      final index = List.generate(clip.length - marker.length, (i) => i)
          .firstWhere(
            (i) => List.generate(
              marker.length,
              (j) => clip[i + j] == marker[j],
            ).every((same) => same),
          );
      final tags = ByteData.sublistView(clip);
      tags.setUint16(index + 8, 1);
      tags.setUint16(index + 10, 1);
      tags.setUint16(index + 12, 1);
      await handle.writeFrom(clip);
      final start = await handle.position();
      final header = ByteData(8)
        ..setUint32(0, sourceBytes - start)
        ..setUint32(4, 0x66726565);
      await handle.writeFrom(header.buffer.asUint8List());
      await handle.setPosition(sourceBytes - 1);
      await handle.writeByte(0);
      await handle.flush();
    } finally {
      await handle.close();
    }
    expect(await file.length(), sourceBytes);
    return file;
  }

  Future<String> hash(File file) async {
    final digest = Sha256();
    await for (final chunk in file.openRead()) {
      digest.add(chunk);
    }
    return digest.close();
  }

  testWidgets(
    'Android stages and encodes a 300 MiB MP4 using file streams',
    (tester) async {
      await tester.runAsync(() async {
        final root = (await media.invokeMethod<String>('storageRoot'))!;
        final id = DateTime.now().microsecondsSinceEpoch
            .toRadixString(16)
            .padLeft(32, '0');
        final dir = Directory('$root/media/fixture-$id')
          ..createSync(recursive: true);
        final source = await fixture('${dir.path}/input.mp4');
        try {
          final digest = await hash(source);
          final staged = (await media.invokeMapMethod<String, Object?>('stage', {
            'id': id,
            'uri':
                'content://com.example.smart_compressor.media/working_media/fixture-$id/input.mp4',
          }))!;
          expect(staged['bytes'], sourceBytes);
          expect(staged['sha256'], digest);
          final result = (await media.invokeMapMethod<String, Object?>(
            'encode',
            {
              'id': id,
              'attempt': id,
              'sourceSha256': digest,
              'keepPhotoMetadata': false,
              'compact': true,
            },
          ))!;
          expect(result['bytes'] as int, inExclusiveRange(0, sourceBytes));
          expect(await hash(source), digest);
        } finally {
          await media.invokeMethod<void>('release', {'id': id});
          await dir.delete(recursive: true);
        }
      });
    },
    skip: !enabled || !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  testWidgets(
    'Windows transfers, encodes, returns and hashes a 300 MiB MP4',
    (tester) async {
      await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp('sc-large-media-');
        final ownedRoot = root.resolveSymbolicLinksSync();
        final store = Directory('${root.path}/store')..createSync();
        final worker =
            '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
        final server = CompanionServer(root: store, worker: worker);
        CompanionClient? client;
        try {
          final source = await fixture('${root.path}/input.mp4');
          final digest = await hash(source);
          await server.start(InternetAddress.loopbackIPv4);
          final invitation = CompanionInvitation.parse(server.invite());
          client = CompanionClient(invitation.peer);
          await client.pair(invitation.code);
          final capabilities = await client.capabilities();
          CompanionClient.checkInput(
            capabilities,
            mime: 'video/mp4',
            profile: 'compact',
            hasAudio: false,
            bytes: sourceBytes,
          );
          final id = 'a' * 32;
          final manifest = <String, dynamic>{
            'item': id,
            'attempt': id,
            'mime': 'video/mp4',
            'profile': 'compact',
            'bytes': sourceBytes,
            'sha256': digest,
            'hasAudio': false,
            'keepPhotoMetadata': false,
          };
          await client.prepare(id, manifest);
          await client.upload(id, source, sourceBytes);
          Map<String, dynamic> status = {};
          for (var i = 0; i < 240; i++) {
            status = await client.status(id);
            if (status['state'] == 'ready' || status['state'] == 'failed') {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
          expect(status['state'], 'ready', reason: '${status['error']}');
          final thumbnail = await server.jobThumbnail(id, digest);
          expect(thumbnail, isNotNull);
          expect(thumbnail!.length, inInclusiveRange(4, 96 * 1024));
          final returned = File('${root.path}/returned.mp4');
          await client.download(
            id,
            returned,
            status['resultBytes'] as int,
            status['resultSha256'] as String,
          );
          expect(await hash(returned), status['resultSha256']);
          expect(await hash(source), digest);
          expect(await server.jobPreviewFile(id, '0' * 64), isNull);
          final preview = await server.jobPreviewFile(id, digest);
          expect(preview, isNotNull);
          expect(await hash(preview!), isIn([digest, status['resultSha256']]));
          await preview.writeAsBytes([0, 1, 2]);
          expect(await server.jobPreviewFile(id, digest), isNull);
        } finally {
          client?.close();
          await server.close();
          if (root.resolveSymbolicLinksSync() != ownedRoot) {
            throw StateError('Fixture path changed');
          }
          await root.delete(recursive: true);
        }
      });
    },
    skip: !enabled || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
