import 'package:flutter/material.dart';

import 'local_jobs.dart';
import 'saved_media_access.dart';
import 'selection_thumbnail_view.dart';

enum SavedResultAction {
  details,
  compare,
  original,
  copy,
  trashOriginal,
  trashCopy,
  refresh,
  hide,
}

class SavedResultCard extends StatefulWidget {
  const SavedResultCard({
    super.key,
    required this.item,
    required this.jobs,
    required this.onAction,
  });
  final LocalItem item;
  final LocalJobs jobs;
  final ValueChanged<SavedResultAction> onAction;
  @override
  State<SavedResultCard> createState() => _SavedResultCardState();
}

class _SavedResultCardState extends State<SavedResultCard> {
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(SavedResultCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refresh();
  }

  void _refresh() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) widget.jobs.refreshSavedAccess([widget.item]);
  });

  static String _bytes(int value) => value < 1024
      ? '$value Б'
      : value < 1024 * 1024
      ? '${(value / 1024).toStringAsFixed(1)} КиБ'
      : '${(value / (1024 * 1024)).toStringAsFixed(1)} МиБ';
  String? _status(String label, SavedAccess state, String? trashState) {
    if (trashState == 'pending') return '$label: ожидаем ответ Android';
    if (trashState == 'uncertain') {
      return '$label: результат корзины не подтверждён';
    }
    return switch (state) {
      SavedAccess.available => null,
      SavedAccess.checking => '$label: проверяем доступ',
      SavedAccess.trashed => '$label в корзине',
      SavedAccess.changed => '$label изменён — выберите его заново',
      SavedAccess.unavailable => '$label недоступен — проверьте доступ к файлу',
    };
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item, jobs = widget.jobs;
    final access = jobs.savedAccess(item);
    final original = access.original == SavedAccess.available;
    final copy = access.copy == SavedAccess.available;
    final busy = jobs.itemBusy(item);
    final primary =
        access.canCompare &&
            item.sourceSha256 != null &&
            item.data['resultSha256'] is String
        ? SavedResultAction.compare
        : copy
        ? SavedResultAction.copy
        : original
        ? SavedResultAction.original
        : null;
    final theme = Theme.of(context);
    final input = item.sourceBytes, output = item.outputBytes;
    final savings = input != null && input > 0 && output != null
        ? (input - output) * 100 / input
        : null;
    final modified = item.data['modified'];
    final date = modified is int && modified > 0 && modified < 253402300799
        ? DateTime.fromMillisecondsSinceEpoch(modified * 1000).toLocal()
        : null;
    final media = item.mime == 'video/mp4' ? 'MP4' : 'JPEG';
    final secondary = date == null
        ? media
        : '$media · ${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
    final actions = <SavedResultAction, String>{
      SavedResultAction.details: 'Параметры копии',
      if (original && primary != SavedResultAction.original)
        SavedResultAction.original: 'Открыть оригинал',
      if (copy && primary != SavedResultAction.copy)
        SavedResultAction.copy: 'Открыть копию',
      if (item.canReviewOriginal && original && copy)
        SavedResultAction.trashOriginal: 'В корзину оригинал…',
      if (item.canTrashCopy && copy)
        SavedResultAction.trashCopy: 'В корзину сжатую копию…',
      if (primary != null)
        SavedResultAction.refresh: 'Проверить доступ к файлам',
      if (item.canHideFromHistory) SavedResultAction.hide: 'Убрать из истории',
    };
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (original || copy)
              GestureDetector(
                onLongPress: busy || primary == null
                    ? null
                    : () => widget.onAction(primary),
                child: SelectionThumbnailView(
                  large: true,
                  store: jobs.thumbnails,
                  id: item.id,
                  name: item.name,
                  mime: item.mime,
                  digest: original
                      ? item.sourceSha256
                      : item.data['resultSha256'] as String?,
                  uri: original ? item.uri : item.savedUri,
                  revision: item.data['sourceRevision'] as String? ?? '',
                ),
              )
            else
              const SizedBox(
                height: 96,
                child: Icon(Icons.image_not_supported_outlined, size: 40),
              ),
            const SizedBox(height: 12),
            if (input != null && output != null)
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(_bytes(input), style: theme.textTheme.titleLarge),
                  const Icon(Icons.arrow_forward, size: 20),
                  Text(_bytes(output), style: theme.textTheme.titleLarge),
                ],
              ),
            if (savings != null)
              Text(
                savings.abs() < .5
                    ? '0 %'
                    : savings >= 0
                    ? '−${savings.toStringAsFixed(0)} %'
                    : '+${(-savings).toStringAsFixed(0)} %',
                style: theme.textTheme.titleMedium,
              ),
            const SizedBox(height: 6),
            Text(secondary, style: theme.textTheme.bodySmall),
            Text(
              item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
            for (final status in [
              _status('Оригинал', access.original, item.originalState),
              _status('Копия', access.copy, item.copyTrashState),
              if (item.receiptPending) 'Ожидаем подтверждение ПК',
            ].whereType<String>())
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Semantics(liveRegion: true, child: Text(status)),
              ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: primary == null
                      ? TextButton.icon(
                          onPressed: busy
                              ? null
                              : () =>
                                    widget.onAction(SavedResultAction.refresh),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Проверить доступ'),
                        )
                      : FilledButton.tonal(
                          onPressed: busy
                              ? null
                              : () => widget.onAction(primary),
                          child: Text(switch (primary) {
                            SavedResultAction.compare => 'Сравнить',
                            SavedResultAction.copy => 'Открыть копию',
                            _ => 'Открыть оригинал',
                          }),
                        ),
                ),
                const SizedBox(width: 4),
                PopupMenuButton<SavedResultAction>(
                  key: ValueKey('result-menu-${item.id}'),
                  tooltip: 'Действия с результатом',
                  enabled: !busy,
                  onSelected: widget.onAction,
                  itemBuilder: (_) => [
                    for (final action in actions.entries)
                      PopupMenuItem(
                        value: action.key,
                        child: Text(action.value),
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
