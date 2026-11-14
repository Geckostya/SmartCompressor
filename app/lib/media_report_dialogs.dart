import 'package:flutter/material.dart';

import 'app_settings.dart';
import 'gallery_destination.dart';
import 'local_jobs.dart';
import 'media_facts.dart';

List<MediaProperty> plannedProperties(
  LocalItem item, {
  required bool compact,
  required bool keepPhotoMetadata,
  required bool onComputer,
  required GalleryDestination destination,
}) {
  final photo = item.mime == 'image/jpeg';
  final percent = compact ? 38 : 65;
  final source = item.sourceMedia;
  final hasAudio =
      source?.flag('hasAudio') ??
      (item.data['hasAudio'] is bool ? item.hasAudio : null);
  return [
    (label: 'Исполнитель', value: onComputer ? 'Компьютер' : 'Телефон'),
    (label: 'Профиль', value: compact ? 'Меньший файл' : 'Качество'),
    (label: 'Копия', value: photo ? 'JPEG' : 'MP4 · H.264'),
    if (!photo && source?.text('videoCodec') == 'video/hevc')
      (label: 'Исходное видео', value: 'HEVC/H.265 → H.264'),
    (
      label: 'Размер отображения',
      value: item.width == null || item.height == null
          ? 'неизвестен до проверки'
          : '${item.width}×${item.height}, без уменьшения',
    ),
    if (photo) ...[
      (label: 'Параметр JPEG', value: '${compact ? 65 : 82}/100, с потерями'),
      (label: 'Ориентация', value: 'нормализовать пиксели, EXIF 1'),
      (
        label: 'Дата и GPS',
        value: keepPhotoMetadata && !onComputer
            ? 'перенести поддерживаемые поля, если они есть'
            : 'не переносить',
      ),
      (label: 'Другие EXIF', value: 'не переносятся'),
    ] else ...[
      (
        label: 'Видеобитрейт',
        value: onComputer
            ? 'цель $percent% от видеобитрейта ПК; 100 кбит/с…32 Мбит/с. При неизвестном исходном — расчёт от 1,8 Мбит/с'
            : 'цель $percent% от общего битрейта исходника, минимум 100 кбит/с. Если он неизвестен — расчёт по размеру кадра',
      ),
      (
        label: 'Частота кадров',
        value: onComputer
            ? 'ПК задаёт частоту исходной дорожки; переменная может стать постоянной'
            : 'сохранить число кадров; частоту не задаём заново',
      ),
      (
        label: 'Звук',
        value: hasAudio == null
            ? 'неизвестно; проверим перед обработкой'
            : !hasAudio
            ? 'без звука'
            : source?.text('audioCodec') == 'audio/mpeg'
            ? 'MP3 → AAC, звук с потерями; прежние каналы и частота'
            : onComputer
            ? 'AAC, прежние каналы/Гц; цель 96 кбит/с моно или 128 кбит/с стерео'
            : 'AAC, прежние каналы и частота; копирование или кодирование определит система',
      ),
      if (source?.flag('colorTagsConflict') == true)
        (
          label: 'Различающиеся цветовые теги',
          value: 'У MP4 и видеопотока разные параметры цвета. Проверим копию по параметрам Android. Сравните изображение перед удалением исходника.',
        ),
      (
        label: 'Метаданные MP4',
        value: 'могут быть утрачены. Проверяется наличие даты/GPS, равенство их значений не сверяется',
      ),
    ],
    (
      label: 'Место',
      value: '${destination.volumeLabel} · ${destination.relative}',
    ),
  ];
}

Widget _heading(BuildContext context, String text) => Semantics(
  header: true,
  child: Text(text, style: Theme.of(context).textTheme.titleMedium),
);

Widget _properties(List<MediaProperty> rows) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    for (final row in rows)
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('${row.label}: ${row.value}'),
      ),
  ],
);

Widget _launchProperties(List<MediaProperty> rows) {
  const details = {'Параметр JPEG', 'Ориентация', 'Видеобитрейт'};
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _properties(
        rows
            .where(
              (row) =>
                  row.label != 'Исполнитель' && !details.contains(row.label),
            )
            .toList(),
      ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Подробности сжатия'),
        children: [
          _properties(
            rows.where((row) => details.contains(row.label)).toList(),
          ),
        ],
      ),
    ],
  );
}

Future<bool> showCompressionReview(
  BuildContext context, {
  required List<LocalItem> items,
  required AppPreferences preferences,
  required bool onComputer,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        clipBehavior: Clip.antiAlias,
        scrollable: true,
        title: Text(onComputer ? 'Сжатие на компьютере' : 'Сжатие на телефоне'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Файлов: ${items.length}. Размер и время заранее неизвестны. '
                'Сжатие с потерями; копия может оказаться больше. Исходники останутся.',
              ),
              for (final item in items) ...[
                const SizedBox(height: 18),
                _heading(context, item.name),
                Text('Исходный размер: ${mediaBytes(item.sourceBytes)}'),
                const SizedBox(height: 8),
                _launchProperties(
                  plannedProperties(
                    item,
                    compact: item.mime == 'image/jpeg'
                        ? preferences.photoCompact
                        : preferences.videoCompact,
                    keepPhotoMetadata: preferences.keepPhotoMetadata,
                    onComputer: onComputer,
                    destination: item.mime == 'image/jpeg'
                        ? preferences.photoDestination
                        : preferences.videoDestination,
                  ),
                ),
                if (item.sourceMedia case final facts?)
                  ExpansionTile(
                    title: const Text('Исходные параметры'),
                    tilePadding: EdgeInsets.zero,
                    children: [_properties(measuredProperties(facts))],
                  )
                else
                  const Text(
                    'Подробные параметры в этой записи не сохранены. Перед обработкой файл будет проверен заново.',
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            key: const Key('confirm-launch'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Начать'),
          ),
        ],
      ),
    ) ??
    false;

String _resultVolume(LocalItem item) {
  if (!const {'image/jpeg', 'video/mp4'}.contains(item.mime)) {
    return 'неизвестен';
  }
  try {
    return item.destination.volumeLabel;
  } on FormatException {
    return 'неизвестен';
  }
}

Future<void> showMediaResult(BuildContext context, LocalItem item) {
  final source = item.sourceMedia;
  final output = item.outputMedia;
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      clipBehavior: Clip.antiAlias,
      scrollable: true,
      title: const Text('Параметры копии'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _heading(context, item.name),
            Text('Исполнитель: ${item.remote ? 'компьютер' : 'телефон'}'),
            Text(
              item.data['compact'] is bool
                  ? 'Профиль: ${item.compact ? 'Меньший файл' : 'Качество'}'
                  : 'Профиль: в этой записи не сохранён',
            ),
            if (item.data['compact'] is bool && item.mime == 'image/jpeg')
              Text('Запрошенный параметр JPEG: ${item.compact ? 65 : 82}/100'),

            if (item.mime == 'image/jpeg')
              Text(
                item.data['keepPhotoMetadata'] is bool
                    ? 'Политика даты/GPS: ${item.keepPhotoMetadata ? 'переносить поддерживаемые поля' : 'не переносить'}'
                    : 'Политика даты/GPS в этой записи не сохранена',
              ),
            Text('Исходник: ${mediaBytes(item.sourceBytes)}'),
            Text('Копия: ${mediaBytes(item.outputBytes)}'),
            if (item.sourceBytes != null && item.outputBytes != null) ...[
              Text(
                'Разница исходник − копия: ${item.sourceBytes! - item.outputBytes!} байт',
              ),
              if (item.sourceBytes! > 0)
                Text(
                  '${mediaNumber((item.sourceBytes! - item.outputBytes!) * 100 / item.sourceBytes!, 1)}% от исходного размера',
                ),
            ],
            const Text(
              'Это разница размеров, а не измеренное освобождение места на телефоне.',
            ),
            if (item.location case final location?) ...[
              const SizedBox(height: 8),
              Text('Место: $location'),
              Text('Накопитель: ${_resultVolume(item)}'),
            ],
            const SizedBox(height: 8),
            Text(
              item.phase == LocalPhase.saved
                  ? 'Сведения последней проверки сохранённой копии. Доступность файла проверяется при открытии и перед запросом корзины.'
                  : 'Копия ещё не опубликована в галерее. Удаление исходника недоступно.',
            ),
            const SizedBox(height: 18),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Параметры исходника'),
              children: [
                if (source != null)
                  _properties(measuredProperties(source))
                else
                  const Text(
                    'Подробные параметры исходника не сохранены или повреждены.',
                  ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Проверенная копия'),
              children: [
                if (output != null)
                  _properties(measuredProperties(output))
                else
                  const Text(
                    'Подробные параметры копии не сохранены или повреждены.',
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (item.mime == 'image/jpeg')
              const Text(
                'Профиль JPEG использует сжатие с потерями и нормализацию ориентации. Другие EXIF не переносятся. Доступные измерения приведены выше.',
              )
            else
              const Text(
                'Видео перекодировано с потерями. Средний битрейт рассчитан по байтам и длительности дорожки. Число кадров и частоты показаны отдельно; средняя частота не описывает переменность кадров. Значения даты/GPS и прочие метаданные MP4 не сравнивались.',
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    ),
  );
}
