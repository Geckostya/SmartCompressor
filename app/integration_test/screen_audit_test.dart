import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/companion_storage_page.dart';
import 'package:smart_compressor/companion_workspace.dart';
import 'package:smart_compressor/destination_dialog.dart';
import 'package:smart_compressor/device_identity_dialogs.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/history_dialogs.dart';
import 'package:smart_compressor/job_history.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_report_dialogs.dart';
import 'package:smart_compressor/media_viewer.dart';

import 'support/jpeg_fixture.dart';

/// Current native-render evidence, synthetic states in an owned temporary root.
/// No OS permissions, publication, external pairing or user storage is changed.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_UI_REVIEW');
  const onlyWidth = String.fromEnvironment('SC_UI_REVIEW_WIDTH');
  const channel = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  const platform = MethodChannel('smartcompressor/companion');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final variant in [
    (360.0, 800.0, 1.0),
    (320.0, 568.0, 2.0),
    (1280.0, 800.0, 2.0),
  ]) {
    testWidgets(
      'all surfaces ${variant.$1}/${variant.$3}',
      (tester) async {
        tester.view.physicalSize = Size(variant.$1, variant.$2);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final root = await Directory.systemTemp.createTemp('sc-all-screens-');
        final previousHitPolicy = WidgetController.hitTestWarningShouldBeFatal;
        WidgetController.hitTestWarningShouldBeFatal = true;
        final owned = root.resolveSymbolicLinksSync();
        final output = Directory(
          Platform.isAndroid
              ? '/data/user/0/com.example.smart_compressor/files/smartcompressor/queue-review/screen-audit'
              : 'build/verification/screen-audit-windows',
        );
        final boundary = GlobalKey();
        final suffix =
            '${Platform.operatingSystem}-${variant.$1.toInt()}-${variant.$3.toInt()}x';
        var infoFails = false;
        messenger.setMockMethodCallHandler(progress, (_) async => null);
        const viewerChannel = MethodChannel('smartcompressor/viewer');
        messenger.setMockMethodCallHandler(viewerChannel, (call) async {
          final args = call.arguments as Map;
          return switch (call.method) {
            'open' =>
              args['uri'] == 'content://review/missing'
                  ? throw PlatformException(code: 'source_missing')
                  : {'session': args['uri'], 'width': 64, 'height': 40},
            'photo' => base64Decode(jpegQuadrantsBase64),
            _ => null,
          };
        });
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => switch (call.method) {
            'storageRoot' => root.path,
            'settingsInfo' =>
              infoFails
                  ? throw PlatformException(code: 'fixture')
                  : {
                      'versionName': '1.0.0',
                      'versionCode': 1,
                      'androidSdk': 29,
                      'freeBytes': 2147483648,
                      'notifications': false,
                    },
            'galleryVolumes' => [
              {'id': 'external_primary', 'name': 'Внутренняя память'},
            ],
            _ => null,
          },
        );
        messenger.setMockMethodCallHandler(
          platform,
          (call) async => switch (call.method) {
            'getStartup' => {'enabled': false, 'conflict': false},
            _ => null,
          },
        );
        Widget app(Widget home) => MaterialApp(
          theme: SmartCompressorApp.theme,
          debugShowCheckedModeBanner: false,
          builder: (context, child) => RepaintBoundary(
            key: boundary,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(variant.$3),
                disableAnimations: true,
              ),
              child: child!,
            ),
          ),
          home: home,
        );
        Future<void> settle() async {
          await tester.pumpAndSettle();
          for (var i = 0; i < 20; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
        }

        Future<void> capture(String name) async {
          await settle();
          expect(tester.takeException(), isNull, reason: name);
          final object =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await object.toImage();
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            await output.create(recursive: true);
            final file = File('${output.path}/$name-$suffix.png');
            await file.writeAsBytes(data!.buffer.asUint8List());
            debugPrint('SC_SCREEN_AUDIT ${file.path}');
          } finally {
            image.dispose();
          }
        }

        Future<void> bottom(String name) async {
          // Lazy lists refine their extent as new, larger text rows are laid out.
          for (var pass = 0; pass < 12; pass++) {
            final states = find
                .byType(Scrollable)
                .evaluate()
                .map((e) => (e as StatefulElement).state)
                .whereType<ScrollableState>();
            for (final state in states) {
              if (state.position.hasContentDimensions &&
                  state.position.maxScrollExtent > 0) {
                state.position.jumpTo(state.position.maxScrollExtent);
              }
            }
            await tester.pump(const Duration(milliseconds: 100));
          }
          await capture('$name-bottom');
        }

        Future<void> dialog(
          String name,
          Future<Object?> Function(BuildContext) show,
        ) async {
          await tester.pumpWidget(
            app(
              Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => show(context),
                    child: const Text('Открыть'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Открыть'));
          await capture(name);
          await bottom(name);
          await tester.pumpWidget(const SizedBox.shrink());
        }

        final store = CompanionStorage(
          settingsDirectory: Directory('${root.path}/settings'),
          defaultRoot: '${root.path}/data',
          worker: '',
        );
        try {
          await tester.pumpWidget(app(const LocalWorkspace()));
          await capture('home-empty');
          await tester.tap(
            find.byKey(const ValueKey('workspace-destination-2')),
          );
          await capture('computers-empty');
          await tester.scrollUntilVisible(
            find.text('Подключить компьютер'),
            140,
            scrollable: find.byType(Scrollable).last,
          );
          await tester.tap(find.text('Подключить компьютер'));
          await capture('pairing-input');
          await bottom('pairing-input');
          await tester.pumpWidget(const SizedBox.shrink());

          final item = <String, Object?>{
            'id': 'a' * 32,
            'attempt': 'b' * 32,
            'phase': 'ready',
            'uri': 'content://review/input',
            'name': 'Поездка_длинное_название_фото.jpg',
            'mime': 'image/jpeg',
            'sourceBytes': 12 * 1048576,
            'sourceSha256': 'c' * 64,
            'width': 6000,
            'height': 5000,
            'resultSha256': 'd' * 64,
            'outputBytes': 4 * 1048576,
            'modified': 1794308400,
          };
          for (final phase in [
            'ready',
            'queued',
            'waiting',
            'cancelPending',
            'publishing',
            'review',
            'saved',
            'failed',
            'cancelled',
          ]) {
            final row = {
              ...item,
              'phase': phase,
              if (phase == 'review') 'outputBytes': 16 * 1048576,
              if (phase == 'saved') 'savedUri': 'content://review/output',
              if (phase == 'saved')
                'location': 'Внутренняя память · Pictures/SmartCompressor',
              if (phase == 'failed') 'error': 'Не хватает места. Освободите память и повторите сохранение.',
              if (phase == 'failed') 'failedAt': 'publishing',
            };
            await File('${root.path}/jobs.jsonl')
                .writeAsString('${jsonEncode(row)}\n');
            await tester.pumpWidget(app(LocalWorkspace(key: UniqueKey())));
            await settle();
            if (phase != 'ready') {
              await tester.tap(
                find.byKey(const ValueKey('workspace-destination-1')),
              );
            }
            if (phase == 'saved' || phase == 'failed') {
              await settle();
              // The previous state was captured at the bottom. PageStorage may
              // restore that offset before this newly loaded job is painted.
              for (final element in find.byType(Scrollable).evaluate()) {
                final state =
                    (element as StatefulElement).state as ScrollableState;
                if (state.position.hasContentDimensions) {
                  state.position.jumpTo(0);
                }
              }
              await tester.pump();
              await tester.scrollUntilVisible(
                find.byKey(
                  Key(phase == 'saved' ? 'jobs-saved' : 'jobs-failed'),
                ),
                80,
                scrollable: find.byType(Scrollable).last,
                maxScrolls: 12,
              );
              final tab = find.byKey(
                Key(phase == 'saved' ? 'jobs-saved' : 'jobs-failed'),
              );
              await tester.ensureVisible(tab);
              await tester.pumpAndSettle();
              expect(tab.hitTestable(), findsOneWidget);
              await tester.tap(tab);
              await tester.pumpAndSettle();
              expect(tester.widget<ChoiceChip>(tab).selected, true);
            }
            await capture('job-$phase');
            await bottom('job-$phase');
            await tester.pumpWidget(const SizedBox.shrink());
          }
          for (final missing in [false, true]) {
            await tester.pumpWidget(
              app(
                MediaViewerPage(
                  title: 'Сравнение',
                  sources: [
                    ViewerSource(
                      uri: missing
                          ? 'content://review/missing'
                          : 'content://review/input',
                      mime: 'image/jpeg',
                      label: 'Оригинал',
                    ),
                    const ViewerSource(
                      uri: 'content://review/output',
                      mime: 'image/jpeg',
                      label: 'Копия',
                    ),
                  ],
                ),
              ),
            );
            await settle();
            await capture(
              missing ? 'compare-missing-original' : 'compare-photo',
            );
            await tester.tap(find.byTooltip('Приблизить'));
            await settle();
            await capture(
              missing ? 'compare-missing-zoom' : 'compare-photo-zoom',
            );
            await tester.pumpWidget(const SizedBox.shrink());
          }
          await dialog(
            'launch-review',
            (context) => showCompressionReview(
              context,
              items: [LocalItem(item)],
              preferences: const AppPreferences(),
              onComputer: false,
            ),
          );
          await dialog(
            'result-report',
            (context) => showMediaResult(
              context,
              LocalItem({
                ...item,
                'phase': 'saved',
                'savedUri': 'content://review/output',
                'location': 'Устройство · Pictures/SmartCompressor/',
              }),
            ),
          );
          final hevc = LocalItem({
            ...item,
            'mime': 'video/mp4',
            'name': 'Телефон_HEVC_пример.mp4',
            'width': 1920,
            'height': 1080,
            'hasAudio': true,
            'sourceMedia': {
              'schema': 1,
              'mime': 'video/mp4',
              'width': 1920,
              'height': 1080,
              'encodedWidth': 1920,
              'encodedHeight': 1080,
              'rotation': 0,
              'durationMs': 3000,
              'frameCount': 90,
              'hasAudio': true,
              'hasDate': false,
              'hasLocation': false,
              'videoCodec': 'video/hevc',
              'audioCodec': 'audio/mpeg',
              'bitDepth': 8,
              'colorSpace': 'bt709',
              'colorRange': 'limited',
              'colorTransfer': 'sdr',
            },
          });
          await dialog(
            'launch-hevc-review',
            (context) => showCompressionReview(
              context,
              items: [hevc],
              preferences: const AppPreferences(),
              onComputer: false,
            ),
          );
          await dialog(
            'destination-missing',
            (context) => showGalleryDestination(
              context,
              current: const GalleryDestination(
                volume: 'missing',
                parent: 'Pictures',
                album: 'SmartCompressor',
              ),
              mime: 'image/jpeg',
              changingAttempt: true,
              loadVolumes: () async => [
                {'id': 'external_primary', 'name': 'Внутренняя память'},
              ],
            ),
          );
          await dialog(
            'history-clear',
            (context) => showHistoryTools(context, 3),
          );
          final report = DiagnosticReport.fromJournal(
            [jsonEncode(item)],
            companion: false,
            hidden: {},
          );
          await dialog(
            'diagnostics',
            (context) => showDiagnosticReport(context, report),
          );
          await dialog(
            'identity',
            (context) => confirmComputerIdentity(
              context,
              computerName: 'Домашний компьютер',
              address: '192.168.1.23:43210',
              certificateDigest: 'a1b2' * 16,
            ),
          );
          await dialog('companion-exit', confirmCompanionExit);

          await tester.runAsync(store.initialize);
          await tester.pumpWidget(app(CompanionStoragePage(storage: store)));
          await capture('storage-setup');
          await tester.runAsync(store.useDefault);
          await tester.pumpWidget(
            app(CompanionStoragePage(key: UniqueKey(), storage: store)),
          );
          await capture('storage-configured');
          await bottom('storage-configured');
          await tester.pumpWidget(app(CompanionEntry(storage: store)));
          await capture('companion-offline');
          await tester.tap(
            find.byKey(const ValueKey('workspace-destination-2')),
          );
          await capture('companion-devices');
          await tester.tap(
            find.byKey(const ValueKey('workspace-destination-1')),
          );
          await capture('companion-jobs-empty');
          await tester.pumpWidget(const SizedBox.shrink());

          infoFails = true;
          await tester.pumpWidget(app(const LocalWorkspace()));
          await settle();
          await tester.tap(
            find.byKey(const ValueKey('workspace-destination-3')),
          );
          await capture('settings-unavailable');
          await bottom('settings-unavailable');
        } finally {
          WidgetController.hitTestWarningShouldBeFatal = previousHitPolicy;
          await tester.pumpWidget(const SizedBox.shrink());
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(progress, null);
          messenger.setMockMethodCallHandler(platform, null);
          messenger.setMockMethodCallHandler(viewerChannel, null);
          await store.close();
          store.dispose();
          if (root.resolveSymbolicLinksSync() != owned) {
            throw StateError('Fixture path changed');
          }
          await root.delete(recursive: true);
        }
      },
      skip:
          !enabled ||
          (onlyWidth.isNotEmpty && onlyWidth != variant.$1.toInt().toString()),
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
