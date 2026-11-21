import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_server.dart';
import 'package:smart_compressor/sha256.dart';

Future<String> fileHash(File file) async {
  if (Platform.isAndroid) {
    // Independent streaming fixture check, outside product media validation.
    // Avoid spending tens of minutes in the debug VM re-hashing a 6 GiB input.
    final result = await Process.run('/system/bin/toybox', [
      'sha256sum',
      file.path,
    ]);
    final digest = RegExp(r'^[a-f0-9]{64}(?= )')
        .firstMatch(result.stdout.toString())
        ?.group(0);
    if (result.exitCode != 0 || digest == null) {
      throw const FileSystemException('Fixture SHA-256 check failed');
    }
    return digest;
  }
  final hash = Sha256();
  await for (final chunk in file.openRead()) {
    hash.add(chunk);
  }
  return hash.close();
}

/// Explicitly opt-in, owned fixtures only. Never publishes to MediaStore.
/// Run one case/process while the external sampler records app/codec memory.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_RESOURCE_BENCH');
  const name = String.fromEnvironment('SC_BENCH_FILE');
  const root = String.fromEnvironment('SC_BENCH_ROOT');
  const allowed = [
    'photo-30mp.jpg',
    'photo-240mp.jpg',
    'tos-720-real.mp4',
    'tos-4k-real.mp4',
    'tos-720-aac.mp4',
    'tos-4k-aac.mp4',
  ];
  const media = MethodChannel('smartcompressor/media');
  testWidgets(
    'resource benchmark $name',
    (tester) async {
      expect(allowed, contains(name));
      await tester.runAsync(() async {
        final input = File(
          Platform.isAndroid
              ? '/sdcard/Android/data/com.example.smart_compressor/files/scbench/$name'
              : '$root/$name',
        );
        expect(await input.exists(), isTrue);
        final inputBytes = await input.length();
        final digest = await fileHash(input);
        final photo = name.endsWith('.jpg');
        final watch = Stopwatch()..start();
        final record = <String, dynamic>{
          'name': name,
          'platform': Platform.operatingSystem,
          'inputBytes': inputBytes,
          'inputSha256': digest,
          'profile': 'compact',
        };
        debugPrint('SC_BENCH_BEGIN ${jsonEncode(record)}');
        try {
          if (Platform.isAndroid) {
            final storage = (await media.invokeMethod<String>('storageRoot'))!;
            final id = DateTime.now().microsecondsSinceEpoch
                .toRadixString(16)
                .padLeft(32, '0');
            final folder = Directory('$storage/media/fixture-$id')
              ..createSync(recursive: true);
            final source = File(
              '${folder.path}/input.${photo ? 'jpg' : 'mp4'}',
            );
            try {
              await input.openRead().pipe(source.openWrite());
              final staged = (await media.invokeMapMethod<String, Object?>(
                'stage',
                {
                  'id': id,
                  'uri':
                      'content://com.example.smart_compressor.media/working_media/fixture-$id/${source.uri.pathSegments.last}',
                },
              ))!;
              record['stagedSeconds'] = watch.elapsedMilliseconds / 1000;
              record['sourceMedia'] = staged['media'];
              expect(staged['bytes'], inputBytes);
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
              record['outputBytes'] = result['bytes'];
              record['outputSha256'] = result['sha256'];
              record['outputMedia'] = result['media'];
              final encoded = File(
                '$storage/media/$id/result-$id.${photo ? 'jpg' : 'mp4'}',
              );
              expect(await fileHash(encoded), result['sha256']);
              final output = Directory('${input.parent.path}/results')
                ..createSync(recursive: true);
              final retained = File('${output.path}/$id-$name');
              await encoded.copy(retained.path);
              record['outputPath'] = retained.path;
            } finally {
              record['stagedSourceUnchanged'] =
                  await source.exists() && await fileHash(source) == digest;
              expect(record['stagedSourceUnchanged'], isTrue);
              await media.invokeMethod<void>('release', {'id': id});
              if (folder.existsSync()) await folder.delete(recursive: true);
            }
          } else if (Platform.isWindows) {
            final temporary = await Directory.systemTemp.createTemp(
              'sc-resource-benchmark-',
            );
            final ownedRoot = temporary.resolveSymbolicLinksSync();
            final server = CompanionServer(
              root: Directory('${temporary.path}/store')..createSync(),
              worker:
                  '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe',
            );
            CompanionClient? client;
            try {
              await server.start(InternetAddress.loopbackIPv4);
              final invitation = CompanionInvitation.parse(server.invite());
              client = CompanionClient(invitation.peer);
              await client.pair(invitation.code);
              final capabilities = await client.capabilities();
              CompanionClient.checkInput(
                capabilities,
                mime: photo ? 'image/jpeg' : 'video/mp4',
                profile: 'compact',
                hasAudio: !photo,
                bytes: inputBytes,
              );
              const id = 'cccccccccccccccccccccccccccccccc';
              await client.prepare(id, {
                'item': id,
                'attempt': id,
                'mime': photo ? 'image/jpeg' : 'video/mp4',
                'bytes': inputBytes,
                'sha256': digest,
                'profile': 'compact',
                'keepPhotoMetadata': false,
                if (!photo) 'hasAudio': true,
              });
              await client.upload(id, input, inputBytes);
              record['uploadedSeconds'] = watch.elapsedMilliseconds / 1000;
              Map<String, dynamic> status;
              do {
                status = await client.status(id);
                if (status['state'] == 'failed' ||
                    status['state'] == 'storage_wait') {
                  throw StateError('${status['state']}: ${status['error']}');
                }
                if (status['state'] == 'ready') break;
                await Future<void>.delayed(const Duration(seconds: 1));
              } while (true);
              record['encodedSeconds'] = watch.elapsedMilliseconds / 1000;
              record['encoderMemory'] = server.lastEncoderMemory;
              record['outputBytes'] = status['resultBytes'];
              record['outputSha256'] = status['resultSha256'];
              final output = Directory('$root/results')
                ..createSync(recursive: true);
              final result = File(
                '${output.path}/${DateTime.now().microsecondsSinceEpoch}-$name',
              );
              await client.download(
                id,
                result,
                status['resultBytes'] as int,
                status['resultSha256'] as String,
                verifyStoredResult: true,
              );
              expect(await fileHash(result), status['resultSha256']);
              record['outputPath'] = result.path;
            } finally {
              client?.close();
              await server.close();
              if (temporary.resolveSymbolicLinksSync() != ownedRoot) {
                throw StateError('Fixture path changed');
              }
              await temporary.delete(recursive: true);
            }
          } else {
            throw UnsupportedError('Native benchmark requires Android/Windows');
          }
          record['outcome'] = 'passed';
        } catch (error) {
          record['outcome'] = 'failed';
          record['error'] = error is PlatformException
              ? error.code
              : error.toString();
          rethrow;
        } finally {
          record['seconds'] = watch.elapsedMilliseconds / 1000;
          record['originalUnchanged'] = await fileHash(input) == digest;
          expect(record['originalUnchanged'], isTrue);
          debugPrint('SC_BENCH_RESULT ${jsonEncode(record)}');
          await Future<void>.delayed(const Duration(seconds: 3));
        }
      });
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 90)),
  );
}
