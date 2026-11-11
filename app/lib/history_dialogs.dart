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
      content: Text(
        'Событий: ${report.eventCount}. В JSON войдут тип устройства, '
        'ID заданий и попыток, порядок стадий, маршрут, коды причин и отметки о копии или квитанции. '
        'Отчёт исключает имена и пути к файлам, хеши, медиа, геометки, '
        'учётные данные и время устройства.',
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
