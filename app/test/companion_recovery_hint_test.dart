import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_recovery_hint.dart';

void main() {
  test('retained-input waits direct recovery to the phone, not a new job', () {
    for (final reason in ['no_space', 'resource_limit', 'storage_error']) {
      final hint = companionRecoveryHint('storage_wait', reason)!;
      expect(hint.toLowerCase(), contains('на телефоне'));
      expect(hint, contains('Сверить и продолжить'));
      expect(hint, contains('Сверить с ПК'));
      expect(hint, isNot(contains('«Повторить»')));
    }
    expect(
      companionRecoveryHint('storage_wait', 'no_space'),
      contains('Освободите место'),
    );
    expect(
      companionRecoveryHint('storage_wait', 'storage_error'),
      contains('доступность рабочего диска'),
    );
    expect(
      companionRecoveryHint('storage_wait', 'resource_limit'),
      contains('меньший исходник'),
    );
  });

  test('terminal failures describe retry with the source, not resume', () {
    for (final reason in ['no_space', 'input_missing', 'result_mismatch']) {
      final hint = companionRecoveryHint('failed', reason)!;
      expect(hint.toLowerCase(), contains('на телефоне'));
      expect(hint, contains('«Повторить»'));
      expect(hint, contains('исходник'));
      expect(hint, isNot(contains('Сверить и продолжить')));
    }
  });

  test(
    'unknown failure reasons ask for details without promising recovery',
    () {
      for (final state in ['storage_wait', 'failed']) {
        for (final reason in [null, 'unexpected_code']) {
          final hint = companionRecoveryHint(state, reason)!;
          expect(hint, contains('подробности ошибки'));
          expect(hint, isNot(contains('«Повторить»')));
          expect(hint, isNot(contains('Сверить и продолжить')));
        }
      }
    },
  );

  test(
    'healthy, cancelled and delivered jobs never display recovery advice',
    () {
      for (final state in [
        null,
        'awaiting_input',
        'receiving',
        'queued',
        'encoding',
        'ready',
        'delivered',
        'cancelled',
      ]) {
        expect(companionRecoveryHint(state, 'no_space'), isNull);
      }
    },
  );
}
