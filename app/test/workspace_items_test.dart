import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/workspace_items.dart';

void main() {
  test('queued and interrupted jobs do not need an allocated attempt', () {
    for (final phase in LocalPhase.values) {
      final item = LocalItem({
        'id': 'fixture',
        'phase': phase.name,
        'name': 'fixture.jpg',
        'uri': 'content://fixture',
      });
      expect(
        isSelectionItem(item),
        [
          LocalPhase.checking,
          LocalPhase.ready,
          LocalPhase.skipped,
        ].contains(phase),
        reason: phase.name,
      );
    }
  });

  test('selection failures and explicit exclusions remain in selection', () {
    expect(
      isSelectionItem(
        const LocalItem({'phase': 'failed', 'failedAt': 'checking'}),
      ),
      isTrue,
    );
    expect(
      isSelectionItem(
        const LocalItem({'phase': 'failed', 'failedAt': 'encoding'}),
      ),
      isFalse,
    );
    expect(
      isSelectionItem(
        const LocalItem({'phase': 'skipped', 'attempt': 'launched-attempt'}),
      ),
      isFalse,
    );
  });
}
