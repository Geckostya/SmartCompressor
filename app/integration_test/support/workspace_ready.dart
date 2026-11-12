import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A settled frame does not mean asynchronous journal/native startup is done.
/// Wait for the same readiness gate that permits the first user media action.
Future<void> waitForWorkspaceReady(WidgetTester tester) async {
  final pick = find.byKey(const Key('pick-media'));
  for (var attempt = 0; attempt < 200; attempt++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (pick.evaluate().isNotEmpty &&
        tester.widget<FilledButton>(pick).onPressed != null) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
  }
  fail('Android workspace initialization did not finish');
}
