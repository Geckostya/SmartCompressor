import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'job_history.dart';

enum HistoryAction { report, clear }

Future<HistoryAction?> showHistoryTools(
  BuildContext context,
  int clearable, {
  bool allowClear = true,
}) => showDialog<HistoryAction>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('История и диагностика'),
    scrollable: true,
    content: Text(
      allowClear
          ? 'Завершённых записей для очистки: $clearable. '
                'Очистка убирает записи из истории и будущих отчётов. '
                'Медиа и служебные записи для сверки сохраняются.'
          : 'Отчёт доступен сейчас. Историю можно очистить после завершения работы.',
    ),
    actions: [
      TextButton(
        autofocus: true,
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
      TextButton(
        onPressed: !allowClear || clearable == 0
            ? null
            : () => Navigator.pop(context, HistoryAction.clear),
        child: const Text('Очистить историю'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, HistoryAction.report),
        child: const Text('Открыть отчёт'),
      ),
    ],
  ),
);

Future<void> showDiagnosticReport(
  BuildContext context,
  DiagnosticReport report,
) async {
  final copy = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('Диагностический отчёт'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Событий: ${report.eventCount}'),
          const SizedBox(height: 16),
          Text('В отчёте', style: Theme.of(context).textTheme.titleMedium),
          const Text(
            'Тип устройства, ID заданий и попыток, стадии, маршрут, '
            'коды причин, отметки о копии и квитанции.',
          ),
          const SizedBox(height: 16),
          Text('Не включается', style: Theme.of(context).textTheme.titleMedium),
          const Text(
            'Имена и пути файлов, хеши, медиа, геометки, '
            'учётные данные и время устройства.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Закрыть'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Копировать JSON'),
        ),
      ],
    ),
  );
  if (copy != true || !context.mounted) return;
  String message;
  try {
    await Clipboard.setData(ClipboardData(text: report.json));
    message = 'Отчёт скопирован.';
  } on PlatformException {
    message = 'Не удалось скопировать отчёт. Повторите попытку.';
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}
