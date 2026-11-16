import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/sha256.dart';
import 'package:smart_compressor/media_viewer.dart';
import 'package:smart_compressor/workspace_items.dart';

/// Physical-device, owned-fixture run. Only the Dart journal is isolated. All
/// source descriptors, encodes, integrity/color checks and publication are real.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_XIAOMI_REVIEW');
  const label = String.fromEnvironment(
    'SC_XIAOMI_LABEL',
    defaultValue: 'baseline',
  );
  const channel = MethodChannel('smartcompressor/media');
  const eventName = 'smartcompressor/media/progress';
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  testWidgets(
    'single long video production pipeline and overall ETA $label',
    (tester) async {
      final root = (await channel.invokeMethod<String>('storageRoot'))!;
      final run = DateTime.now().microsecondsSinceEpoch
          .toRadixString(16)
          .padLeft(32, 'a');
      final journal = Directory('$root/xiaomi-review/$label-$run')
        ..createSync(recursive: true);
      final fixture = Directory('$root/media/fixture-$run')
        ..createSync(recursive: true);
      final input = File('${fixture.path}/long.mp4');
      await File(
        '/sdcard/Android/data/com.example.smart_compressor/files/sc_xiaomi_review_20261115/long-bt601.mp4',
      ).openRead().pipe(input.openWrite());
      final uri =
          'content://com.example.smart_compressor.media/working_media/fixture-$run/long.mp4';
      var picks = 0;
      final workflow = <String, Object?>{};
      if (label == 'workflow') {
        for (final name in ['append', 'excluded']) {
          await input.openRead().pipe(
            File('${fixture.path}/$name.mp4').openWrite(),
          );
        }
        File('${fixture.path}/bad.mp4').writeAsBytesSync(List.filled(24, 0));
      }
      if (label == 'finalcheck') {
        final readers = <Map<String, Object?>>[];
        for (final kind in ['extended', 'ordinary']) {
          final probe = File('${fixture.path}/probe-$kind.mp4');
          await File(
            '/sdcard/Android/data/com.example.smart_compressor/files/sc_xiaomi_review_20261115/probe-$kind.mp4',
          ).openRead().pipe(probe.openWrite());
          final probeId =
              '${kind == 'extended' ? '1' : '2'}${run.substring(1)}';
          try {
            final facts = await channel.invokeMapMethod<String, Object?>(
              'prepareMetadata',
              {
                'id': probeId,
                'uri':
                    'content://com.example.smart_compressor.media/working_media/fixture-$run/probe-$kind.mp4',
              },
            );
            readers.add({
              'kind': kind,
              'accepted': true,
              'media': facts?['media'],
            });
          } on PlatformException catch (error) {
            readers.add({
              'kind': kind,
              'accepted': false,
              'code': error.code,
              'message': error.message,
            });
          }
        }
        File('${journal.path}/reader-probes.json')
            .writeAsStringSync(jsonEncode(readers));
      }
      Future<Object?> forward(MethodCall call) async {
        final reply = await messenger.delegate.send(
          channel.name,
          codec.encodeMethodCall(call),
        );
        if (reply == null) throw MissingPluginException();
        return codec.decodeEnvelope(reply);
      }

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'storageRoot') return journal.path;
        if (call.method == 'pick') {
          picks++;
          if (label == 'workflow' && picks == 2) {
            return [
              for (final name in ['append', 'bad', 'excluded'])
                {
                  'uri':
                      'content://com.example.smart_compressor.media/working_media/fixture-$run/$name.mp4',
                  'name': 'SC_Xiaomi_owned_$name.mp4',
                  'mime': 'video/mp4',
                },
            ];
          }
          return [
            {
              'uri': uri,
              'name': 'SC_Xiaomi_owned_long.mp4',
              'mime': 'video/mp4',
            },
          ];
        }
        return forward(call);
      });
      final boundary = GlobalKey();
      final native = <Map<String, Object?>>[];
      final samples = <Map<String, Object?>>[];
      final watch = Stopwatch();
      LocalJobs? jobs;
      void observe() {
        if (jobs == null || !watch.isRunning) return;
        final estimate = jobs.overallProgress;
        samples.add({
          'elapsedMs': watch.elapsedMilliseconds,
          'progress': jobs.progress,
          'overallFraction': estimate.fraction,
          'remainingMs': estimate.remaining?.inMilliseconds,
          'scope': estimate.scope.name,
          'stage': jobs.progressStage,
          'stalled': estimate.stalled,
          'phase': jobs.items.isEmpty ? null : jobs.items.first.phase.name,
          'queueRunning': jobs.queueRunning,
        });
      }

      Future<void> frame() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }

      try {
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: SmartCompressorApp.theme,
              home: const LocalWorkspace(),
            ),
          ),
        );
        for (var i = 0; i < 200; i++) {
          await frame();
          final dynamic state = tester.state(find.byType(LocalWorkspace));
          jobs = state.jobs as LocalJobs;
          if (jobs.canSelect) break;
        }
        expect(jobs!.canSelect, true);
        jobs.addListener(observe);
        messenger.delegate.setMessageHandler(eventName, (message) {
          if (message != null && watch.isRunning) {
            final event = codec.decodeEnvelope(message);
            if (event is Map) {
              native.add({
                'elapsedMs': watch.elapsedMilliseconds,
                for (final key in [
                  'id',
                  'progress',
                  'phase',
                  'estimatedRemainingMs',
                  'elapsedMsNative',
                  'currentOutputBytes',
                ])
                  if (event[key] != null) key.toString(): event[key],
              });
            }
          }
          return messenger.handlePlatformMessage(eventName, message, null);
        });
        await tester.runAsync(() => jobs!.select());
        expect(jobs.items.single.phase, LocalPhase.ready);
        final id = jobs.items.single.id;
        watch.start();
        await tester.runAsync(
          () => jobs!.start(
            photoCompact: false,
            videoCompact: true,
            keepPhotoMetadata: true,
            keepVideoMetadata: true,
            expectedReadyIds: {id},
            waitForCompletion: false,
            videoDestination: const GalleryDestination(
              parent: 'Movies',
              album: 'SC_Xiaomi_Owned_Review',
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
        var captured = false;
        var appended = false, compared = false;
        while (jobs.busy && watch.elapsed < const Duration(minutes: 15)) {
          await frame();
          if (label == 'workflow' && !appended && (jobs.progress ?? 0) >= .25) {
            appended = true;
            final before = jobs.overallProgress;
            await tester.runAsync(() => jobs!.select());
            final excluded = jobs.items.singleWhere(
              (item) => item.name == 'SC_Xiaomi_owned_excluded.mp4',
            );
            await tester.runAsync(() => jobs!.exclude(excluded));
            expect(jobs.items.where(isSelectionItem).map((item) => item.name), [
              'SC_Xiaomi_owned_append.mp4',
            ]);
            final append = jobs.items.singleWhere(
              (item) => item.phase == LocalPhase.ready,
            );
            expect(
              jobs.items.where((item) => item.phase == LocalPhase.failed),
              hasLength(1),
            );
            expect(jobs.activeId, id);
            await tester.runAsync(
              () => jobs!.start(
                photoCompact: false,
                videoCompact: true,
                keepPhotoMetadata: true,
                keepVideoMetadata: true,
                expectedReadyIds: {append.id},
                waitForCompletion: false,
                videoDestination: const GalleryDestination(
                  parent: 'Movies',
                  album: 'SC_Xiaomi_Owned_Review',
                ),
              ),
            );
            final after = jobs.overallProgress;
            workflow['append'] = {
              'elapsedMs': watch.elapsedMilliseconds,
              'beforeFraction': before.fraction,
              'afterFraction': after.fraction,
              'beforeEtaMs': before.remaining?.inMilliseconds,
              'afterEtaMs': after.remaining?.inMilliseconds,
              'scope': after.scope.name,
              'activeUnchanged': jobs.activeId == id,
              'queued': jobs.queueItems.length,
              'excludedInIntake': jobs.items
                  .where(isSelectionItem)
                  .any((item) => item.id == excluded.id),
            };
          }
          if (label == 'workflow' &&
              !compared &&
              jobs.items.any(
                (item) => item.id == id && item.phase == LocalPhase.saved,
              ) &&
              jobs.busy) {
            compared = true;
            final saved = jobs.items.singleWhere((item) => item.id == id);
            unawaited(
              showMediaViewer(
                tester.element(find.byType(LocalWorkspace)),
                title: 'Fixture comparison',
                sources: [
                  ViewerSource(
                    uri: uri,
                    label: 'Original fixture',
                    mime: 'video/mp4',
                    sha256: saved.sourceSha256,
                  ),
                  ViewerSource(
                    uri: saved.savedUri!,
                    label: 'Saved fixture',
                    mime: 'video/mp4',
                    sha256: saved.data['resultSha256'] as String,
                  ),
                ],
              ),
            );
            await tester.pump();
            dynamic viewer;
            for (var n = 0; n < 200; n++) {
              await frame();
              viewer = tester.state(find.byType(MediaViewerPage));
              if ((viewer.views as Iterable<dynamic>).every(
                (dynamic view) => view.ready || view.error != null,
              )) {
                break;
              }
            }
            final ready = (viewer.views as Iterable<dynamic>).every(
              (dynamic view) => view.ready && view.error == null,
            );
            workflow['comparisonReady'] = ready;
            if (ready) {
              await tester.tap(find.byTooltip('Приблизить'));
              await tester.pump();
              final startX = viewer.x, startY = viewer.y;
              for (final side in ['up', 'left', 'right', 'down']) {
                expect(find.byKey(ValueKey('pan-$side')), findsOneWidget);
                await tester.tap(find.byKey(ValueKey('pan-$side')));
                await tester.pump();
              }
              workflow['fourPanControls'] = true;
              workflow['sharedZoom'] = viewer.zoom;
              workflow['panRoundTrip'] =
                  (viewer.x - startX).abs() < .01 &&
                  (viewer.y - startY).abs() < .01;
              final render =
                  boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await render.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              File('${journal.path}/comparison.png')
                  .writeAsBytesSync(bytes!.buffer.asUint8List());
              image.dispose();
              workflow['queueContinuedDuringComparison'] = jobs.queueRunning;
            }
            Navigator.of(tester.element(find.byType(MediaViewerPage))).pop();
            await tester.pump();
          }
          if (!captured && (jobs.progress ?? 0) > .25) {
            final render =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await render.toImage();
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            File('${journal.path}/queue-progress.png')
                .writeAsBytesSync(data!.buffer.asUint8List());
            image.dispose();
            captured = true;
          }
        }
        observe();
        final item = jobs.items.singleWhere((item) => item.id == id);
        final digest = Sha256();
        await for (final bytes in input.openRead()) {
          digest.add(bytes);
        }
        final result = {
          'label': label,
          'wallMs': watch.elapsedMilliseconds,
          'phase': item.phase.name,
          'errorCode': item.data['errorCode'],
          'error': item.data['error'],
          'sourceBytes': input.lengthSync(),
          'sourceSha256': digest.close(),
          'outputBytes': item.outputBytes,
          'savedUri': item.savedUri,
          'resultSha256': item.data['resultSha256'],
          'codecBackend': item.data['codecBackend'],
          'savedName': item.savedName,
          'native': native,
          'samples': samples,
          'workflow': workflow,
          'items': [
            for (final row in jobs.items)
              {
                'id': row.id,
                'name': row.name,
                'phase': row.phase.name,
                'queueOrder': row.data['queueOrder'],
                'errorCode': row.data['errorCode'],
              },
          ],
        };
        File('${journal.path}/result.json')
            .writeAsStringSync(jsonEncode(result));
        final candidate = File('$root/media/$id/result-${item.attempt}.mp4');
        if (candidate.existsSync()) {
          await candidate.openRead().pipe(
            File('${journal.path}/owned-output.mp4').openWrite(),
          );
        }
        File('$root/xiaomi-review/latest-$label.json').writeAsStringSync(
          jsonEncode({'folder': journal.path, 'result': result}),
        );
        debugPrint(
          'SC_XIAOMI_RESULT ${jsonEncode({'label': label, 'wallMs': result['wallMs'], 'phase': item.phase.name, 'errorCode': item.data['errorCode'], 'folder': journal.path})}',
        );
        expect(jobs.busy, false);
        expect(item.phase, anyOf(LocalPhase.saved, LocalPhase.review));
        if (label == 'workflow') {
          expect(appended, true);
          expect(compared, true);
          expect(
            jobs.items.where((item) => item.phase == LocalPhase.saved),
            hasLength(2),
          );
          expect(workflow['comparisonReady'], true);
          expect(workflow['fourPanControls'], true);
        }
      } finally {
        jobs?.removeListener(observe);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        messenger.setMockMethodCallHandler(channel, null);
        // Own source fixture and all evidence remain for restart/integrity checks.
      }
    },
    skip: !Platform.isAndroid || !enabled,
    timeout: const Timeout(Duration(minutes: 18)),
  );
}
