import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'job_history.dart';
import 'local_jobs.dart';

enum HistoryAction { report, clear, restore }

Future<HistoryAction?> showHistoryTools(
  BuildContext context,
  int clearable, {
  bool allowClear = true,
  List<LocalItem>? hidden,
}) => showDialog<HistoryAction>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('История и диагностика'),
    scrollable: true,
    content: Text(
      allowClear
          ? 'Завершённых записей: $clearable. Файлы сохраняются. '
                '${hidden == null ? '' : 'Вернуть записи можно через раздел «Скрытые».'}'
          : 'Отчёт доступен сейчас. Историю можно очистить после завершения работы.',
    ),
    actions: [
      if (hidden != null && hidden.isNotEmpty)
        TextButton(
          onPressed: () => Navigator.pop(context, HistoryAction.restore),
          child: Text('Скрытые (${hidden.length})'),
        ),
      TextButton(
        autofocus: true,
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
      TextButton(
        onPressed: !allowClear || clearable == 0
            ? null
            : () => Navigator.pop(context, HistoryAction.clear),
        child: Text(hidden == null ? 'Очистить историю' : 'Скрыть завершённые'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, HistoryAction.report),
        child: const Text('Открыть отчёт'),
      ),
    ],
  ),
);

Future<Set<String>?> showHistoryArchive(
  BuildContext context,
  List<LocalItem> items,
) {
  final selected = <String>{};
  return showDialog<Set<String>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('Скрытые результаты'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Восстановление записи не перемещает файлы из корзины.'),
            for (final item in items)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(item.name),
                value: selected.contains(item.id),
                onChanged: (value) => update(() {
                  if (value == true) {
                    selected.add(item.id);
                  } else {
                    selected.remove(item.id);
                  }
                }),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed: selected.isEmpty
                ? null
                : () => Navigator.pop(context, selected),
            child: const Text('Вернуть в историю'),
          ),
        ],
      ),
    ),
  );
}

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
