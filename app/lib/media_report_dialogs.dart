import 'package:flutter/material.dart';

import 'app_settings.dart';
import 'gallery_destination.dart';
import 'local_jobs.dart';
import 'media_facts.dart';

List<MediaProperty> plannedProperties(
  LocalItem item, {
  required bool compact,
  required bool keepPhotoMetadata,
  bool keepVideoMetadata = true,
  required bool onComputer,
  required GalleryDestination destination,
}) {
  final photo = item.mime == 'image/jpeg';
  final target = item.videoTarget(compact: compact, onComputer: onComputer);
  final source = item.sourceMedia;
  final conversion = onComputer
      ? null
      : colorConversionLabel(source?.text('colorConversion'));
  final autoHevc =
      !onComputer &&
      source?.text('videoCodec') == 'video/hevc' &&
      source?.integer('bitDepth') == 8 &&
      source?.text('colorSpace') == 'bt709' &&
      source?.text('colorRange') == 'limited' &&
      source?.text('colorTransfer') == 'sdr' &&
      source?.flag('colorTagsConflict') != true &&
      !const {'MKV', 'WebM'}.contains(source?.text('container'));
  final videoOutput = autoHevc ? 'MP4 · HEVC или H.264' : 'MP4 · H.264';
  final hasAudio =
      source?.flag('hasAudio') ??
      (item.data['hasAudio'] is bool ? item.hasAudio : null);
  return [
    (label: 'Исполнитель', value: onComputer ? 'Компьютер' : 'Телефон'),
    (label: 'Профиль', value: compact ? 'Меньший файл' : 'Качество'),
    (label: 'Копия', value: photo ? 'JPEG' : videoOutput),
    if (!photo &&
        source != null &&
        (source.text('videoCodec') != 'video/avc' ||
            (source.text('container') ?? 'MP4') != 'MP4'))
      (
        label: 'Исходное видео',
        value:
            "${source.text('container') ?? 'MP4'} · ${source.videoCodecLabel} → $videoOutput",
      ),
    if (conversion != null) (label: 'Преобразование цвета', value: conversion),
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
        label: 'Целевой видеобитрейт',
        value: target != null
            ? '$target кбит/с'
            : onComputer
            ? 'рассчитает ПК перед кодированием'
            : 'неизвестен до чтения параметров',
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
            : source?.audioCodecLabel != null &&
                  source?.audioCodecLabel != 'AAC'
            ? '${source!.audioCodecLabel} → AAC, звук с потерями, прежние каналы и частота'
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
        label: 'Дата и GPS',
        value: keepVideoMetadata && !onComputer
            ? 'сохранить и проверить значения'
            : 'не переносить',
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

Future<bool> showCompressionReview(
  BuildContext context, {
  required List<LocalItem> items,
  required AppPreferences preferences,
  required bool onComputer,
}) async {
  final convertsColor =
      !onComputer &&
      items.any(
        (item) =>
            colorConversionLabel(item.sourceMedia?.text('colorConversion')) !=
            null,
      );
  final plans = {
    for (final item in items)
      item.id: plannedProperties(
        item,
        compact: item.mime == 'image/jpeg'
            ? preferences.photoCompact
            : preferences.videoCompact,
        keepPhotoMetadata: preferences.keepPhotoMetadata,
        keepVideoMetadata: preferences.keepVideoMetadata,
        onComputer: onComputer,
        destination: item.mime == 'image/jpeg'
            ? preferences.photoDestination
            : preferences.videoDestination,
      ),
  };
  const primary = {
    'Профиль',
    'Размер отображения',
    'Целевой видеобитрейт',
    'Дата и GPS',
    'Место',
  };
  final common = <String, Set<MediaProperty>>{};
  for (final mime
      in items.map((item) => item.mime).whereType<String>().toSet()) {
    final group = items.where((item) => item.mime == mime).toList();
    common[mime] = plans[group.first.id]!
        .where(
          (row) =>
              primary.contains(row.label) &&
              group.every((item) => plans[item.id]!.contains(row)),
        )
        .toSet();
  }
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          clipBehavior: Clip.antiAlias,
          scrollable: true,
          title: Text(
            onComputer ? 'Сжатие на компьютере' : 'Сжатие на телефоне',
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Файлов: ${items.length}. Исходники останутся.'),
                const SizedBox(height: 12),
                for (final group in common.entries) ...[
                  _heading(
                    context,
                    group.key == 'image/jpeg' ? 'Фото · JPEG' : 'Видео · MP4',
                  ),
                  _properties(group.value.toList()),
                ],
                const Text(
                  'Сжатие с потерями. Перед корзиной сравните копию с оригиналом.',
                ),
                for (final item in items) ...[
                  const SizedBox(height: 18),
                  _heading(context, item.name),
                  Text('Исходный размер: ${mediaBytes(item.sourceBytes)}'),
                  const SizedBox(height: 8),
                  _properties(
                    plans[item.id]!
                        .where(
                          (row) =>
                              (primary.contains(row.label) &&
                                  !(common[item.mime]?.contains(row) ??
                                      false)) ||
                              const {
                                'Исходное видео',
                                'Различающиеся цветовые теги',
                                'Преобразование цвета',
                              }.contains(row.label) ||
                              (row.label == 'Звук' &&
                                  row.value.contains('→ AAC')),
                        )
                        .toList(),
                  ),
                ],
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Подробности сжатия'),
                  children: [
                    for (final item in items) ...[
                      _heading(context, item.name),
                      _properties(
                        plans[item.id]!
                            .where(
                              (row) =>
                                  !primary.contains(row.label) &&
                                  !const {
                                    'Исполнитель',
                                    'Исходное видео',
                                    'Различающиеся цветовые теги',
                                    'Преобразование цвета',
                                  }.contains(row.label) &&
                                  !(row.label == 'Звук' &&
                                      row.value.contains('→ AAC')),
                            )
                            .toList(),
                      ),
                      if (item.sourceMedia case final facts?)
                        _properties(measuredProperties(facts)),
                    ],
                  ],
                ),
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
              child: Text(convertsColor ? 'Сжать с преобразованием' : 'Начать'),
            ),
          ],
        ),
      ) ??
      false;
}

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
            if (item.mime == 'video/mp4') ...[
              if (item.data['avcFallback'] == true)
                const Text('Вместо HEVC использован совместимый H.264.'),
              if (colorConversionLabel(item.colorConversion)
                  case final conversion?)
                Text(conversion),
              if (item.videoTarget(
                    compact: item.compact,
                    onComputer: item.remote,
                  )
                  case final target?)
                Text('Целевой видеобитрейт: $target кбит/с'),
              Text(
                'Дата и GPS: ${item.keepVideoMetadata ? 'сохранять доступные' : 'не переносить'}',
              ),
            ],
            Text('Исходник: ${mediaBytes(item.sourceBytes)}'),
            Text('Копия: ${mediaBytes(item.outputBytes)}'),
            if (item.data['trashExpires'] case final int expires)
              Text(
                'Оригинал: срок корзины до ${DateTime.fromMillisecondsSinceEpoch(expires * 1000).toLocal()}',
              ),
            if (item.data['copyTrashExpires'] case final int expires)
              Text(
                'Копия: срок корзины до ${DateTime.fromMillisecondsSinceEpoch(expires * 1000).toLocal()}',
              ),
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
              Text(
                item.data['captureMetadataVerified'] == true
                    ? 'Дата и GPS проверены в MP4. Другие метаданные не перенесены.'
                    : 'В этой записи проверка значений даты и GPS не сохранена.',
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
