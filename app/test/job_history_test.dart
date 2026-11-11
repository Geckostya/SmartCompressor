import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/history_dialogs.dart';
import 'package:smart_compressor/job_history.dart';
import 'package:smart_compressor/local_jobs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = 'a' * 32;
  final other = 'b' * 32;
  final attempt = 'c' * 32;

  List<Map<String, dynamic>> events(DiagnosticReport report) =>
      ((jsonDecode(report.json) as Map)['events'] as List)
          .cast<Map<String, dynamic>>();

  test('export orders journal events and allows only safe fields', () {
    final report = DiagnosticReport.fromJournal(
      [
        jsonEncode({
          'id': id,
          'attempt': attempt,
          'phase': 'sending',
          'peerKey': 'SECRET',
          'timestamp': 42,
          'name': 'private.jpg',
          'uri': 'content://private',
          'sourceSha256': 'secret-hash',
          'latitude': 44.8,
        }),
        jsonEncode({
          'id': other,
          'phase': 'saved',
          'savedUri': 'content://hidden',
        }),
        jsonEncode({
          'id': id,
          'attempt': attempt,
          'phase': 'waiting',
          'timestamp': 1,
          'error': 'user-specific file path',
          'errorCode': 'transfer_timeout',
          'remoteReady': true,
        }),
        jsonEncode({'id': id, 'phase': 'not_allowed', 'error': 'SECRET'}),
      ],
      companion: false,
      hidden: {other},
    );

    expect(events(report), [
      {
        'sequence': 1,
        'item': id,
        'attempt': attempt,
        'phase': 'sending',
        'route': 'computer',
      },
      {
        'sequence': 2,
        'item': id,
        'attempt': attempt,
        'phase': 'waiting',
        'route': 'phone',
        'reason': 'transfer_timeout',
        'remoteReady': true,
      },
    ]);
    expect(report.eventCount, 2);
    expect(report.json, isNot(contains('SECRET')));
  });

  test('Windows export ignores credentials and unknown error text', () {
    final report = DiagnosticReport.fromJournal(
      [
        jsonEncode({'peer': 'TOP_SECRET'}),
        jsonEncode({'acceptingNew': false}),
        jsonEncode({
          'job': {
            'id': attempt,
            'item': id,
            'attempt': attempt,
            'state': 'failed',
            'owner': 'TOP_SECRET',
            'error': 'C:/private/clip.mp4',
          },
        }),
      ],
      companion: true,
      hidden: {},
    );

    expect(events(report).single, {
      'sequence': 1,
      'job': attempt,
      'item': id,
      'attempt': attempt,
      'phase': 'failed',
      'route': 'computer',
      'reason': 'other_error',
    });
  });

  test('phone cleanup survives restart and keeps pending receipts', () async {
    final directory = await Directory.systemTemp.createTemp('sc-history-');
    final journal = File('${directory.path}/jobs.jsonl');
    final original = File('${directory.path}/original.jpg')
      ..writeAsStringSync('input');
    final copy = File('${directory.path}/copy.jpg')
      ..writeAsStringSync('output');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const media = MethodChannel('smartcompressor/media');
    var releaseCalls = 0;
    messenger.setMockMethodCallHandler(media, (call) async {
      switch (call.method) {
        case 'storageRoot':
          return directory.path;
        case 'readPeer':
          return null;
        case 'release':
          releaseCalls++;
          return null;
        default:
          throw StateError('Unexpected media operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(media, null);
      directory.deleteSync(recursive: true);
    });
    final rows = [
      jsonEncode({
        'id': id,
        'phase': 'saved',
        'uri': original.uri.toString(),
        'savedUri': copy.uri.toString(),
      }),
      jsonEncode({
        'id': other,
        'phase': 'saved',
        'uri': 'content://second',
        'receiptPending': true,
      }),
    ];
    await journal.writeAsString("${rows.join('\n')}\n");

    final jobs = LocalJobs();
    addTearDown(jobs.dispose);
    await jobs.initialize();
    final before = releaseCalls;
    await jobs.clearHistory({id, other});
    expect(releaseCalls, before);
    expect(jobs.visibleItems.map((j) => j.id), [other]);
    expect(jobs.items.map((j) => j.id), [id, other]);
    expect(events((await jobs.diagnosticReport())!).single['item'], other);

    final reopened = LocalJobs();
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.visibleItems.map((j) => j.id), [other]);
    expect(original.readAsStringSync(), 'input');
    expect(copy.readAsStringSync(), 'output');
  });

  testWidgets('report preview requires a separate copy action', (tester) async {
    final report = DiagnosticReport.fromJournal(
      [],
      companion: false,
      hidden: {},
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showDiagnosticReport(context, report),
                child: const Text('Открыть отчёт'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть отчёт'));
    await tester.pumpAndSettle();
    expect(find.text('Диагностический отчёт'), findsOneWidget);
    expect(copied, isNull);
    await tester.tap(find.text('Копировать JSON'));
    await tester.pumpAndSettle();
    expect(copied, report.json);
  });
}
