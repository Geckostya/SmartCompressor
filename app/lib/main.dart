import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'app_settings.dart';
import 'workspace_navigation.dart';
import 'workspace_items.dart';
import 'destination_dialog.dart';
import 'gallery_destination.dart';
import 'settings_page.dart';
import 'companion_workspace.dart';
import 'history_dialogs.dart';
import 'local_jobs.dart';
import 'media_profile_choice.dart';
import 'media_report_dialogs.dart';
import 'media_catalog.dart';
import 'media_picker_page.dart';
import 'selection_thumbnail_view.dart';
import 'companion_client.dart' show CompanionInvitation;
import 'device_identity_dialogs.dart';

void main() => runApp(const SmartCompressorApp());

enum _ComputerAction { changeAddress, forget, confirmPairing }

class SmartCompressorApp extends StatelessWidget {
  const SmartCompressorApp({super.key});

  static ThemeData get theme {
    const colors = ColorScheme.light(
      primary: Color(0xff40604b),
      onPrimary: Color(0xfffffdf5),
      surface: Color(0xfff4f2eb),
      onSurface: Color(0xff292b26),
      onSurfaceVariant: Color(0xff565d52),
      surfaceContainerHighest: Color(0xffdce5d8),
      outlineVariant: Color(0xffb5c3b3),
      secondary: Color(0xff40604b),
      onSecondary: Color(0xfffffdf5),
      secondaryContainer: Color(0xffe5eec9),
      onSecondaryContainer: Color(0xff292b26),
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SmartCompressor',
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Platform.isAndroid
          ? const LocalWorkspace()
          : const CompanionEntry(),
    );
  }
}

class LocalWorkspace extends StatefulWidget {
  const LocalWorkspace({super.key});

  @override
  State<LocalWorkspace> createState() => _LocalWorkspaceState();
}

class _LocalWorkspaceState extends State<LocalWorkspace> {
  late final LocalJobs jobs;
  late final AppSettings settings;
  late final Listenable changes;
  bool get keepPhotoMetadata => settings.value.keepPhotoMetadata;
  bool _reviewingLaunch = false;
  int _section = 0;
  Set<String>? _launchIds;

  Future<void> _pickMedia() async {
    if (jobs.busy) return;
    final selection = await Navigator.of(context).push<MediaPickerResult>(
      MaterialPageRoute(
        builder: (_) =>
            MediaPickerPage(history: catalogHistory(jobs.visibleItems)),
      ),
    );
    if (!mounted || selection == null || jobs.busy) return;
    if (selection.systemPicker) {
      await jobs.select();
    } else if (selection.entries.isNotEmpty) {
      await jobs.selectCatalog(
        selection.entries.map((entry) => entry.uri).toList(),
      );
    }
  }

  void _showStartedJobs() {
    final ids = _launchIds;
    if (ids == null || !mounted) return;
    if (jobs.items.any(
      (item) => ids.contains(item.id) && !isSelectionItem(item),
    )) {
      _launchIds = null;
      if (_section == 0) setState(() => _section = 1);
    }
  }

  bool get canConfigure => !jobs.busy && settings.canEdit && !_reviewingLaunch;

  @override
  void initState() {
    super.initState();
    jobs = LocalJobs();
    jobs.addListener(_showStartedJobs);
    settings = AppSettings();
    changes = Listenable.merge([jobs, settings]);
    unawaited(jobs.initialize());
    unawaited(settings.initialize());
  }

  @override
  void dispose() {
    jobs.removeListener(_showStartedJobs);
    jobs.dispose();
    settings.dispose();
    super.dispose();
  }

  Future<void> _settings() async {
    setState(() => _section = 3);
  }

  Future<void> _start(bool onComputer) async {
    if (!canConfigure) return;
    final preferences = settings.value;
    final selection = jobs.items
        .where((item) => item.phase == LocalPhase.ready)
        .toList();
    if (selection.isEmpty) return;
    setState(() => _reviewingLaunch = true);
    try {
      final confirmed = await showCompressionReview(
        context,
        items: selection,
        preferences: preferences,
        onComputer: onComputer,
      );
      if (!confirmed || !mounted) return;
      _launchIds = selection.map((item) => item.id).toSet();
      await jobs.start(
        photoCompact: preferences.photoCompact,
        videoCompact: preferences.videoCompact,
        keepPhotoMetadata:
            !onComputer &&
            preferences.keepPhotoMetadata &&
            selection.any((item) => item.mime == 'image/jpeg'),
        photoDestination: preferences.photoDestination,
        videoDestination: preferences.videoDestination,
        onComputer: onComputer,
        expectedReadyIds: selection.map((item) => item.id).toSet(),
      );
    } finally {
      _launchIds = null;
      if (mounted) setState(() => _reviewingLaunch = false);
    }
  }

  Future<void> _destination(bool photo) async {
    final selected = await showGalleryDestination(
      context,
      current: photo
          ? settings.value.photoDestination
          : settings.value.videoDestination,
      mime: photo ? 'image/jpeg' : 'video/mp4',
    );
    if (selected == null || !mounted) return;
    await settings.save(
      photo
          ? settings.value.copyWith(photoDestination: selected)
          : settings.value.copyWith(videoDestination: selected),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _section == 0,
    onPopInvokedWithResult: (didPop, result) {
      if (!didPop) setState(() => _section = 0);
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          const [
            'SmartCompressor',
            'Задания',
            'Компьютеры',
            'Настройки',
          ][_section],
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        leading: _section == 0
            ? null
            : BackButton(onPressed: () => setState(() => _section = 0)),
        actions: [
          IconButton(
            key: const Key('open-settings'),
            tooltip: 'Настройки и помощь',
            onPressed: _settings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: WorkspaceNavigation(
        selectedIndex: _section,
        onSelected: (index) => setState(() => _section = index),
        labels: const ['Сжать', 'Задания', 'Компьютеры', 'Настройки'],
        icons: const [
          Icons.compress,
          Icons.view_list_outlined,
          Icons.computer_outlined,
          Icons.settings_outlined,
        ],
        child: SafeArea(
          child: ListenableBuilder(
            listenable: changes,
            builder: (context, _) {
              if (_section == 3) {
                return SettingsPage(
                  settings: settings,
                  jobs: jobs,
                  embedded: true,
                );
              }
              if (_section == 2) return _computers(context);
              final allItems = jobs.visibleItems;
              final items = allItems
                  .where(
                    (item) => _section == 0
                        ? isSelectionItem(item)
                        : !isSelectionItem(item),
                  )
                  .toList();
              final ready = items.where(
                (item) => item.phase == LocalPhase.ready,
              );
              final hasPhotos = ready.any((item) => item.mime == 'image/jpeg');
              final hasVideo = ready.any((item) => item.mime == 'video/mp4');
              final keepMetadata = hasPhotos && keepPhotoMetadata;
              return LayoutBuilder(
                builder: (context, size) => Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1192),
                    child: ListView(
                      key: PageStorageKey('workspace-$_section'),
                      padding: EdgeInsets.symmetric(
                        horizontal: size.maxWidth <= 750 ? 15 : 32,
                        vertical: 12,
                      ),
                      children: [
                        if (_section == 1)
                          _summary(context, items)
                        else ...[
                          Text(
                            'Сжать фото и видео',
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Выберите файлы, проверьте параметры и начните. '
                            'Оригиналы останутся на месте.',
                          ),
                          if (allItems.any((item) => !isSelectionItem(item)))
                            TextButton.icon(
                              onPressed: () => setState(() => _section = 1),
                              icon: const Icon(Icons.view_list_outlined),
                              label: const Text(
                                'Перейти к заданиям и результатам',
                              ),
                            ),
                        ],
                        if (!settings.ready || settings.error != null) ...[
                          const SizedBox(height: 8),
                          Semantics(
                            liveRegion: true,
                            child: Text(settings.error ?? 'Читаем настройки'),
                          ),
                          if (!settings.ready && !settings.working)
                            TextButton(
                              onPressed: _settings,
                              child: const Text('Открыть настройки'),
                            ),
                        ],
                        const SizedBox(height: 18),
                        if (jobs.error case final error?) ...[
                          Semantics(liveRegion: true, child: Text(error)),
                          const SizedBox(height: 12),
                        ],
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            if (_section == 0)
                              FilledButton.icon(
                                key: const Key('pick-media'),
                                onPressed: jobs.busy ? null : _pickMedia,
                                icon: const Icon(Icons.add),
                                label: const Text('Выбрать фото и видео'),
                              ),
                            if (_section == 1)
                              TextButton.icon(
                                onPressed: jobs.canReadHistory
                                    ? _history
                                    : null,
                                icon: const Icon(Icons.history),
                                label: const Text('История'),
                              ),
                            if (jobs.needsResume &&
                                !jobs.busy &&
                                (_section == 1 ||
                                    items.any((item) => item.interrupted)))
                              OutlinedButton(
                                onPressed: jobs.resume,
                                child: Text(
                                  items.any(
                                        (item) =>
                                            item.phase ==
                                                LocalPhase.cancelPending ||
                                            item.receiptPending,
                                      )
                                      ? 'Сверить с ПК'
                                      : 'Сверить и продолжить',
                                ),
                              ),
                            if (jobs.canCancel &&
                                (_section == 1 ||
                                    items.any(
                                      (item) => item.id == jobs.activeId,
                                    )))
                              OutlinedButton(
                                onPressed: _confirmCancel,
                                child: const Text('Отменить очередь'),
                              ),
                            if (_section == 1 &&
                                items
                                        .where((item) => item.canReviewOriginal)
                                        .length >
                                    1)
                              OutlinedButton(
                                onPressed: jobs.busy
                                    ? null
                                    : () => _reviewOriginals(
                                        items
                                            .where(
                                              (item) => item.canReviewOriginal,
                                            )
                                            .toList(),
                                      ),
                                child: const Text(
                                  'Выбрать оригиналы для корзины',
                                ),
                              ),
                          ],
                        ),
                        if (items.isEmpty) ...[
                          const SizedBox(height: 18),
                          Text(
                            jobs.busy
                                ? 'Открываем хранилище или ждём выбора файлов'
                                : _section == 1
                                ? 'Пока нет заданий. Выберите файлы в разделе «Сжать».'
                                : 'JPEG и MP4 с видео H.264. Результат сохраняется отдельной копией.',
                          ),
                        ],
                        if (ready.isNotEmpty) ...[
                          const SizedBox(height: 18),
                          ExpansionTile(
                            key: const PageStorageKey('compression-options'),
                            title: const Text('Параметры сжатия'),
                            subtitle: const Text(
                              'Качество, метаданные и место сохранения',
                            ),
                            childrenPadding: const EdgeInsets.only(bottom: 12),
                            children: [
                              _profile(
                                context,
                                hasPhotos: hasPhotos,
                                hasVideo: hasVideo,
                              ),
                            ],
                          ),
                          if (jobs.computer != null &&
                              !keepMetadata &&
                              hasVideo) ...[
                            const SizedBox(height: 8),
                            const Text(
                              'На ПК переменная частота кадров может стать постоянной.',
                            ),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              FilledButton(
                                key: const Key('start-local'),
                                onPressed: !canConfigure
                                    ? null
                                    : () => _start(false),
                                child: Text(
                                  'Сжать на телефоне (${ready.length})',
                                ),
                              ),
                              if (jobs.computer != null)
                                OutlinedButton(
                                  key: const Key('start-computer'),
                                  onPressed: !canConfigure || keepMetadata
                                      ? null
                                      : () => _start(true),
                                  child: Text('Сжать на ПК (${ready.length})'),
                                ),
                            ],
                          ),
                          if (jobs.computer != null && keepMetadata)
                            const Text(
                              'Для сжатия на ПК отключите сохранение даты и геометки.',
                            ),
                        ],
                        const SizedBox(height: 12),
                        LayoutBuilder(
                          builder: (context, bounds) {
                            final columns =
                                bounds.maxWidth >= 900 &&
                                    MediaQuery.textScalerOf(context)
                                            .scale(14) <=
                                        20
                                ? 3
                                : bounds.maxWidth >= 650
                                ? 2
                                : 1;
                            final width =
                                (bounds.maxWidth - 12 * (columns - 1)) /
                                columns;
                            return Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                for (final item in items)
                                  SizedBox(
                                    width: width,
                                    child: _item(context, item),
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _computers(BuildContext context) => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      Text('Компьютеры', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 12),
      Text(
        jobs.pendingComputer != null
            ? 'Сопряжение не завершено. Сверьте подключение со спутником.'
            : jobs.computer != null
            ? 'Компьютер сохранён. Перед передачей проверим связь и доверие.'
            : 'Для сжатия на ПК включите приём в спутнике Windows '
                  'и скопируйте одноразовое приглашение.',
      ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          onPressed: jobs.busy ? null : _computerDialog,
          icon: const Icon(Icons.computer_outlined),
          label: Text(
            jobs.computer != null || jobs.pendingComputer != null
                ? 'Управлять подключением'
                : 'Подключить компьютер',
          ),
        ),
      ),
      const SizedBox(height: 16),
      const Text('Можно сжимать на телефоне без подключения к компьютеру.'),
      if (jobs.error case final error?)
        Semantics(liveRegion: true, child: Text(error)),
    ],
  );

  Widget _summary(BuildContext context, List<LocalItem> items) {
    final saved = items.where((item) => item.phase == LocalPhase.saved);
    final failed = items
        .where((item) => item.phase == LocalPhase.failed)
        .length;
    final excluded = items.where((item) => item.excludedFromSelection).length;
    final trashed = saved
        .where((item) => item.originalState == 'trashed')
        .length;
    final measured = saved.where(
      (item) => item.sourceBytes != null && item.outputBytes != null,
    );
    final difference = measured.fold<int>(
      0,
      (sum, item) => sum + item.sourceBytes! - item.outputBytes!,
    );
    final differenceLabel = measured.isEmpty
        ? 'нет данных'
        : difference == 0
        ? 'без изменения (0 байт)'
        : '${difference > 0 ? 'меньше' : 'больше'} на ${_bytes(difference.abs())}';
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text('Очередь', style: theme.textTheme.headlineSmall),
            ),
            const SizedBox(height: 8),
            Text('Файлов: ${items.length}  ·  Сохранено: ${saved.length}'),
            if (failed > 0 || excluded > 0)
              Semantics(
                liveRegion: true,
                child: Text(
                  [
                    'Готово ${items.where((item) => item.phase == LocalPhase.ready).length}',
                    if (failed > 0) 'Требуют действия $failed',
                    if (excluded > 0) 'Исключено $excluded',
                  ].join('  ·  '),
                ),
              ),
            if (saved.isNotEmpty) Text('Разница размеров: $differenceLabel.'),
            if (measured.length < saved.length)
              Text(
                'Без данных о размере: ${saved.length - measured.length}. '
                'Они не включены в разницу.',
              ),
            if (trashed > 0) Text('Оригиналов отправлено в корзину: $trashed'),
          ],
        ),
      ),
    );
  }

  Widget _profile(
    BuildContext context, {
    required bool hasPhotos,
    required bool hasVideo,
  }) {
    final photoOptions = hasPhotos
        ? SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Сохранить доступные дату и геометку JPEG'),
            value: keepPhotoMetadata,
            onChanged: !canConfigure
                ? null
                : (value) => settings.save(
                    settings.value.copyWith(keepPhotoMetadata: value),
                  ),
          )
        : const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasPhotos)
          MediaProfileChoice(
            photo: true,
            compact: settings.value.photoCompact,
            onChanged: !canConfigure
                ? null
                : (value) => settings.save(
                    settings.value.copyWith(photoCompact: value),
                  ),
          ),
        if (hasPhotos && hasVideo) const SizedBox(height: 18),
        if (hasVideo)
          MediaProfileChoice(
            photo: false,
            compact: settings.value.videoCompact,
            onChanged: !canConfigure
                ? null
                : (value) => settings.save(
                    settings.value.copyWith(videoCompact: value),
                  ),
          ),
        KeyedSubtree(
          key: const Key('photo-metadata-options'),
          child: MediaQuery.disableAnimationsOf(context)
              ? photoOptions
              : AnimatedSize(
                  alignment: Alignment.topLeft,
                  duration: kThemeAnimationDuration,
                  child: photoOptions,
                ),
        ),
        const Text('Сжатие с потерями. Размер копии может не уменьшиться.'),
        const Text('Размер кадра и наличие звука сохраняются'),
        if (hasPhotos)
          Text(
            'Фото: JPEG · ${settings.value.photoDestination.relative} · ${settings.value.photoDestination.volumeLabel}. Другие EXIF не переносятся.',
          ),
        if (hasVideo)
          Text(
            'Видео: MP4/H.264, AAC при наличии · ${settings.value.videoDestination.relative} · ${settings.value.videoDestination.volumeLabel}.',
          ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (hasPhotos)
              TextButton(
                onPressed: canConfigure ? () => _destination(true) : null,
                child: const Text('Место для фото'),
              ),
            if (hasVideo)
              TextButton(
                onPressed: canConfigure ? () => _destination(false) : null,
                child: const Text('Место для видео'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _item(BuildContext context, LocalItem item) {
    final active = jobs.busy && jobs.activeId == item.id;
    final status =
        !jobs.busy &&
            item.interrupted &&
            item.phase != LocalPhase.waiting &&
            item.phase != LocalPhase.cancelPending
        ? 'Требуется сверка'
        : switch (item.phase) {
            LocalPhase.checking => 'Проверка файла',
            LocalPhase.ready => 'Готов к запуску',
            LocalPhase.queued => 'В очереди',
            LocalPhase.encoding => 'Сжимаем на телефоне',
            LocalPhase.sending => 'Отправляем на ПК',
            LocalPhase.onComputer => 'Обработка на ПК',
            LocalPhase.receiving => 'Возвращаем готовую копию с ПК',
            LocalPhase.waiting => 'Ожидает продолжения',
            LocalPhase.cancelPending =>
              item.remote ? 'Отмена ожидает ПК' : 'Останавливаем задание',
            LocalPhase.review => 'Экономии нет',
            LocalPhase.publishing => 'Сохраняем отдельную копию',
            LocalPhase.saved => 'Копия сохранена',
            LocalPhase.skipped =>
              item.excludedFromSelection
                  ? 'Исключён из пакета'
                  : 'Копия отклонена',
            LocalPhase.failed =>
              item.needsSourceSelection
                  ? 'Нужно выбрать исходник'
                  : 'Требуется действие',
            LocalPhase.cancelled => 'Отменено',
          };
    final showResult =
        item.phase == LocalPhase.review || item.phase == LocalPhase.saved;
    return Card(
      key: ValueKey(item.id),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GestureDetector(
                  onLongPress: jobs.busy || item.originalState == 'trashed'
                      ? null
                      : () => jobs.open(item, original: true),
                  child: SelectionThumbnailView(
                    large: true,
                    store: jobs.thumbnails,
                    id: item.id,
                    name: item.name,
                    mime: item.mime,
                    digest: item.sourceSha256,
                    regenerate:
                        !jobs.busy &&
                            !item.canRelease &&
                            item.sourceSha256 != null
                        ? () => jobs.refreshSelectionThumbnail(item)
                        : null,
                  ),
                ),
                const SizedBox(height: 12),
                if (item.sourceBytes case final bytes?)
                  Text(
                    showResult && item.outputBytes != null
                        ? '${_bytes(bytes)} → ${_bytes(item.outputBytes!)}'
                        : _bytes(bytes),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                Text(
                  item.mime == 'video/mp4'
                      ? 'Видео · MP4'
                      : item.mime == 'image/jpeg'
                      ? 'Фото · JPEG'
                      : 'Тип ещё не проверен',
                ),
                Text(
                  item.data['modified'] is int
                      ? _mediaDate(item.data['modified'] as int)
                      : 'Дата неизвестна',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Semantics(
                  container: true,
                  liveRegion: true,
                  excludeSemantics: true,
                  label: '${item.name}. $status',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(status, key: ValueKey('status-${item.id}')),
                    ],
                  ),
                ),
              ],
            ),
            if (item.receiptPending)
              const Text('Квитанция ожидает подтверждения ПК'),
            if (isSelectionItem(item))
              if (verifiedCompressionHistory(item, jobs.visibleItems)
                  case final history?)
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 6),
                  child: Text(history),
                ),
            if (item.phase == LocalPhase.waiting && item.remoteReady)
              const Text('Последний ответ ПК: копия готова'),
            if (item.width != null) Text('${item.width}×${item.height}'),
            if (showResult)
              if (_sizeDifference(item) case final change?) Text(change),
            if (showResult && item.mime == 'video/mp4')
              Text(item.hasAudio ? 'H.264 · звук AAC' : 'H.264 · без звука'),
            if (item.phase != LocalPhase.cancelled)
              if (item.error case final failure?) Text(failure),
            if (item.location case final location?) Text(location),
            if (item.destinationChange case final change?)
              Text(
                'Смена места ещё не завершена: ${GalleryDestination.fromJson(change['destination'], mime: item.mime!).relative}. Выполните сверку.',
              ),
            if (_originalStatus(item) case final originalStatus?)
              Semantics(liveRegion: true, child: Text(originalStatus)),
            if (showResult && item.mime == 'image/jpeg')
              Text(
                'Дата: ${item.hasDate ? 'сохранена' : 'отсутствует'} · '
                'Геометка: ${item.hasLocation ? 'сохранена' : 'отсутствует'}',
              ),
            if (active) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: jobs.progress,
                semanticsLabel: 'Ход текущего этапа',
                semanticsValue: jobs.progress == null ? 'Определяется' : null,
              ),
            ],
            Wrap(
              spacing: 8,
              children: [
                if (!showResult &&
                    item.mime != null &&
                    item.originalState != 'trashed')
                  TextButton.icon(
                    onPressed: jobs.busy
                        ? null
                        : () => jobs.open(item, original: true),
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Просмотр'),
                  ),
                if (item.canExclude)
                  TextButton(
                    onPressed: jobs.busy ? null : () => jobs.exclude(item),
                    child: Semantics(
                      label: 'Исключить ${item.name}',
                      excludeSemantics: true,
                      child: const Text('Исключить'),
                    ),
                  ),
                if (item.canChangeDestination)
                  TextButton(
                    key: ValueKey('change-destination-${item.id}'),
                    onPressed: jobs.busy
                        ? null
                        : () => _changePublicationDestination(item),
                    child: const Text('Изменить место сохранения'),
                  ),
                if (item.recoverablePublication)
                  TextButton(
                    onPressed: jobs.busy ? null : () => _confirmCancel(item),
                    child: const Text('Отменить сохранение'),
                  ),
                if (item.phase == LocalPhase.failed)
                  TextButton(
                    onPressed: jobs.busy
                        ? null
                        : () => item.needsSourceSelection
                              ? jobs.reselectSource(item)
                              : jobs.retry(item),
                    child: Text(
                      item.needsSourceSelection
                          ? item.sourceSha256 == null
                                ? 'Выбрать другой файл'
                                : 'Выбрать исходник снова'
                          : item.destinationChange != null
                          ? 'Завершить смену места'
                          : 'Повторить',
                    ),
                  ),
                if (!jobs.busy && item.canCancelItem)
                  TextButton(
                    onPressed: () => _confirmCancel(item),
                    child: const Text('Отменить задание'),
                  ),
                if (showResult) ...[
                  TextButton(
                    onPressed: jobs.busy
                        ? null
                        : () => showMediaResult(context, item),
                    child: Semantics(
                      label: 'Параметры копии ${item.name}',
                      excludeSemantics: true,
                      child: const Text('Параметры копии'),
                    ),
                  ),
                  if (item.mime == 'image/jpeg' &&
                      item.originalState != 'trashed')
                    TextButton(
                      onPressed: jobs.busy ? null : () => _comparePhoto(item),
                      child: const Text('Сравнить фото'),
                    ),
                  if (item.originalState != 'trashed')
                    TextButton(
                      onPressed: jobs.busy
                          ? null
                          : () => jobs.open(item, original: true),
                      child: const Text('Открыть исходник'),
                    ),
                  TextButton(
                    onPressed: jobs.busy
                        ? null
                        : () => jobs.open(item, original: false),
                    child: const Text('Открыть копию'),
                  ),
                ],
                if (item.canReviewOriginal)
                  TextButton(
                    onPressed: jobs.busy
                        ? null
                        : () => _reviewOriginals([item]),
                    child: const Text('Удалить оригинал…'),
                  ),
                if (item.phase == LocalPhase.review) ...[
                  TextButton(
                    onPressed: jobs.busy ? null : () => jobs.skipCopy(item),
                    child: const Text('Отказаться от копии'),
                  ),
                  TextButton(
                    onPressed: jobs.busy ? null : () => jobs.keepCopy(item),
                    child: const Text('Сохранить копию'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _mediaDate(int seconds) {
    if (seconds <= 0 || seconds > 253402300799) return 'Дата неизвестна';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
  }

  Future<void> _changePublicationDestination(LocalItem item) async {
    final selected = await showGalleryDestination(
      context,
      current: item.destination,
      mime: item.mime!,
      changingAttempt: true,
    );
    if (selected != null && mounted) {
      await jobs.changeDestination(item, selected);
    }
  }

  Future<void> _comparePhoto(LocalItem item) async {
    final previews = jobs.photoComparison(item);
    var showCopy = false;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Сравнение фото'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.name),
              if (_sizeDifference(item) case final change?) Text(change),
              const SizedBox(height: 8),
              FutureBuilder(
                future: previews,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return const Text('Не удалось загрузить фото');
                  }
                  final images = snapshot.data;
                  if (images == null) {
                    return const LinearProgressIndicator(
                      semanticsLabel: 'Загружаем фото для сравнения',
                    );
                  }
                  return StatefulBuilder(
                    builder: (context, setPreviewState) {
                      final bytes = showCopy ? images.copy : images.original;
                      final label = showCopy ? 'Копия' : 'Исходник';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('Исходник'),
                                selected: !showCopy,
                                showCheckmark: false,
                                avatar: Icon(
                                  showCopy
                                      ? Icons.radio_button_unchecked
                                      : Icons.radio_button_checked,
                                ),
                                onSelected: (_) =>
                                    setPreviewState(() => showCopy = false),
                              ),
                              ChoiceChip(
                                label: const Text('Копия'),
                                selected: showCopy,
                                showCheckmark: false,
                                avatar: Icon(
                                  showCopy
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_unchecked,
                                ),
                                onSelected: (_) =>
                                    setPreviewState(() => showCopy = true),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          AspectRatio(
                            aspectRatio: 4 / 3,
                            child: bytes == null
                                ? Center(
                                    child: Text(
                                      showCopy
                                          ? 'Копия недоступна или изменилась'
                                          : 'Исходник недоступен или изменился',
                                    ),
                                  )
                                : Image.memory(
                                    bytes,
                                    fit: BoxFit.contain,
                                    semanticLabel: label,
                                    errorBuilder: (context, error, stack) =>
                                        const Center(
                                          child: Text(
                                            'Не удалось показать фото',
                                          ),
                                        ),
                                  ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  static String? _sizeDifference(LocalItem item) {
    final input = item.sourceBytes;
    final output = item.outputBytes;
    if (input == null || input <= 0 || output == null) return null;
    final difference = output - input;
    if (difference == 0) return 'Размер не изменился';
    final delta = difference.abs();
    final percent = delta * 100 / input;
    final percentLabel = percent < 0.05
        ? '< 0,1'
        : percent.toStringAsFixed(1).replaceAll('.', ',');
    final direction = difference > 0 ? 'Больше' : 'Меньше';
    return '$direction на ${_bytes(delta)} ($percentLabel %)';
  }

  String? _originalStatus(LocalItem item) => switch (item.originalState) {
    'trashed' =>
      item.data['trashExpires'] is int
          ? 'Оригинал в корзине до ${_trashDate(item.data['trashExpires'] as int)}'
          : 'Оригинал в системной корзине',
    'pending' => 'Ожидаем ответ Android по оригиналу',
    'denied' => 'Android не разрешил переместить оригинал.',
    'kept' => 'После прерывания оригинал найден на месте.',
    'blocked' => LocalJobs.originalReason(
      item.data['originalIssue'] as String?,
    ),
    'uncertain' =>
      'Итог операции не подтверждён. Проверьте оригинал в галерее.',
    _ => null,
  };

  String _trashDate(int seconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$day.$month.${date.year}';
  }

  Future<void> _reviewOriginals(List<LocalItem> items) async {
    final checks = await jobs.checkOriginals(items);
    if (!mounted || checks.isEmpty) return;
    final selected = <String>{
      if (items.length == 1 && checks[items.single.id] == null) items.single.id,
    };
    final reviewed = await showDialog<List<LocalItem>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final chosen = items
              .where((item) => selected.contains(item.id))
              .toList();
          final bytes = chosen.fold<int>(
            0,
            (total, item) => total + (item.sourceBytes ?? 0),
          );
          return AlertDialog(
            scrollable: true,
            title: const Text('Оригиналы в корзину'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Сохранённые копии останутся. Срок хранения оригиналов задаёт Android. Синхронизация галереи может повлиять на их доступность.',
                ),
                const SizedBox(height: 12),
                for (final item in items)
                  if (!checks.containsKey(item.id) || checks[item.id] != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const SizedBox(
                        width: 48,
                        child: Icon(Icons.lock_outline),
                      ),
                      title: Text(item.name),
                      subtitle: Text(
                        checks[item.id] ?? LocalJobs.originalReason(null),
                      ),
                    )
                  else
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: selected.contains(item.id),
                      title: Text(item.name),
                      subtitle: Tooltip(
                        message:
                            item.savedName ??
                            item.location ??
                            'Сохранённая копия',
                        child: Text(
                          'Копия ${_bytes(item.outputBytes ?? 0)}\n${item.location ?? 'Галерея'}',
                        ),
                      ),
                      onChanged:
                          chosen.length >= 20 && !selected.contains(item.id)
                          ? null
                          : (value) => update(() {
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
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Выбрано ${chosen.length} из ${items.length} · ${_bytes(bytes)}',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Оставить'),
                      ),
                      FilledButton(
                        onPressed: chosen.isEmpty
                            ? null
                            : () => Navigator.pop(context, chosen),
                        child: const Text('Запросить доступ'),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    if (reviewed != null && mounted) await jobs.trashOriginals(reviewed);
  }

  Future<void> _history() async {
    final ids = {
      for (final item in jobs.visibleItems)
        if (item.canHideFromHistory) item.id,
    };
    final action = await showHistoryTools(
      context,
      ids.length,
      allowClear: !jobs.busy,
    );
    if (!mounted) return;
    switch (action) {
      case HistoryAction.clear:
        await jobs.clearHistory(ids);
      case HistoryAction.report:
        final report = await jobs.diagnosticReport();
        if (report != null && mounted) {
          await showDiagnosticReport(context, report);
        }
      case null:
        break;
    }
  }

  Future<void> _computerDialog() async {
    final pending = jobs.pendingComputer;
    final computer = jobs.computer ?? pending;
    if (computer != null) {
      final action = await showDialog<_ComputerAction>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(
            pending == null
                ? 'Сопряжённый компьютер'
                : 'Сопряжение не завершено',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DeviceIdentityDetails(
                computerName: jobs.trustedComputer!.computerName,
                phoneName: jobs.trustedComputer!.phoneName,
                address: computer,
                certificateDigest: jobs.trustedComputer!.pin,
                pairingId: pending == null
                    ? jobs.trustedComputer!.pairingId
                    : null,
              ),
              const SizedBox(height: 18),
              Text(
                pending == null
                    ? '$computer\nЕсли убрать сопряжение с телефона, передача на этот ПК остановится. '
                          'Доступ телефона и хранящиеся копии можно убрать отдельно в спутнике.'
                    : '$computer\nВключите приём на ПК и запустите сверку. '
                          'Для нового приглашения уберите прежнюю привязку в спутнике.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Закрыть'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, _ComputerAction.changeAddress),
              child: const Text('Изменить адрес'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(context, _ComputerAction.forget),
              child: const Text('Убрать с телефона'),
            ),
            if (pending != null)
              FilledButton(
                onPressed: () =>
                    Navigator.pop(context, _ComputerAction.confirmPairing),
                child: const Text('Сверить сопряжение'),
              ),
          ],
        ),
      );
      if (!mounted) return;
      switch (action) {
        case _ComputerAction.changeAddress:
          await _computerAddressDialog(computer);
        case _ComputerAction.forget:
          await jobs.forgetComputer();
        case _ComputerAction.confirmPairing:
          await jobs.confirmComputerPairing();
        case null:
          break;
      }
      return;
    }
    final value = await showCompanionInvitation(context);
    if (value == null || !mounted) return;
    final CompanionInvitation invitation;
    try {
      invitation = CompanionInvitation.parse(value);
    } on FormatException {
      await jobs.pairComputer(value);
      return;
    }
    if (!mounted) return;
    final phoneName = await editDeviceName(
      context,
      title: 'Имя этого телефона',
      initial: 'Телефон',
    );
    if (phoneName == null || !mounted) return;
    final confirmed = await confirmComputerIdentity(
      context,
      computerName: invitation.peer.computerName,
      address: invitation.peer.address.authority,
      certificateDigest: invitation.peer.pin,
    );
    if (confirmed && mounted) {
      await jobs.pairComputer(value, phoneName: phoneName);
    }
  }

  Future<void> _computerAddressDialog(String current) async {
    var address = current;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Новый адрес компьютера'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Введите IP и порт из строки приёма в спутнике.'),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: current,
              decoration: const InputDecoration(labelText: 'IP и порт'),
              keyboardType: TextInputType.url,
              enableSuggestions: false,
              autocorrect: false,
              maxLength: 64,
              onChanged: (value) => address = value,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, address),
            child: const Text('Проверить и сохранить'),
          ),
        ],
      ),
    );
    if (value != null && mounted) await jobs.changeComputerAddress(value);
  }

  Future<void> _confirmCancel([LocalItem? item]) async {
    final action = item == null
        ? 'Отменить очередь'
        : item.recoverablePublication
        ? 'Отменить сохранение'
        : 'Отменить задание';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('$action?'),
        content: Text(
          item == null
              ? 'Отменим текущую работу и задания в очереди. Опубликованные копии и исходники сохранятся.'
              : item.recoverablePublication
              ? '${item.name}\n\nОткажемся от рабочей копии и незавершённого сохранения. Исходник останется. Если копия уже опубликована, подтвердим её сохранение. Отмена на ПК может ждать связи.'
              : '${item.name}\n\nИсходник останется. Если ПК недоступен, отправим отмену при следующей сверке.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            autofocus: true,
            child: const Text('Продолжить работу'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      if (item == null) {
        await jobs.cancel();
      } else {
        await jobs.cancelItem(item);
      }
    }
  }

  static String _bytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МиБ';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} КиБ';
    return '$bytes байт';
  }
}

Future<String?> showCompanionInvitation(BuildContext context) {
  var invitation = '';
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('Подключить компьютер'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Включите приём в спутнике. Скопируйте приглашение и вставьте его сюда.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('computer-invitation'),
            decoration: const InputDecoration(labelText: 'Приглашение'),
            maxLength: 1024,
            minLines: 2,
            maxLines: 3,
            enableSuggestions: false,
            autocorrect: false,
            onChanged: (value) => invitation = value,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Назад'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, invitation),
          child: const Text('Подключить'),
        ),
      ],
    ),
  );
}
