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
import 'queue_progress.dart';
import 'media_profile_choice.dart';
import 'media_report_dialogs.dart';
import 'media_catalog.dart';
import 'media_picker_page.dart';
import 'media_viewer.dart';
import 'selection_thumbnail_view.dart';
import 'saved_result_card.dart';
import 'saved_media_access.dart';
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
      dialogTheme: const DialogThemeData(
        insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      ),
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

class _LocalWorkspaceState extends State<LocalWorkspace>
    with WidgetsBindingObserver {
  late final LocalJobs jobs;
  late final AppSettings settings;
  late final Listenable changes;
  bool get keepPhotoMetadata => settings.value.keepPhotoMetadata;
  bool _reviewingLaunch = false;
  int _section = 0;
  int _jobSection = 0; // Runnable/awaiting action, saved, failed.
  Set<String>? _launchIds;

  Future<void> _pickMedia() async {
    if (!jobs.canSelect || !settings.ready) return;
    if (Platform.isAndroid &&
        (settings.value.keepPhotoMetadata ||
            settings.value.keepVideoMetadata)) {
      await jobs.requestMediaLocation();
      if (!mounted || !jobs.canSelect) return;
    }
    final selection = await Navigator.of(context).push<MediaPickerResult>(
      MaterialPageRoute(
        builder: (_) => MediaPickerPage(
          history: catalogHistory(jobs.items),
          initialShowCompressed: settings.value.showCompressed,
          onShowCompressedChanged: (value) =>
              settings.save(settings.value.copyWith(showCompressed: value)),
        ),
      ),
    );
    if (!mounted || selection == null || !jobs.canSelect) return;
    if (selection.systemPicker) {
      await jobs.select();
    } else if (selection.entries.isNotEmpty) {
      await jobs.selectCatalog(
        selection.entries.map((entry) => entry.uri).toList(),
        names: {for (final entry in selection.entries) entry.uri: entry.name},
      );
    }
    if (mounted && _section == 1) setState(() => _section = 0);
  }

  void _showStartedJobs() {
    final ids = _launchIds;
    if (ids == null || !mounted) return;
    if (jobs.items.any(
      (item) => ids.contains(item.id) && !isSelectionItem(item),
    )) {
      _launchIds = null;
      if (_section == 0) {
        final launched = jobs.items.where((item) => ids.contains(item.id));
        setState(() {
          _section = 1;
          _jobSection =
              launched.any(
                (item) => item.interrupted || item.phase == LocalPhase.review,
              )
              ? 0
              : launched.any((item) => item.phase == LocalPhase.failed)
              ? 2
              : 1;
        });
      }
    }
  }

  bool get canConfigure =>
      jobs.canEnqueue && settings.canEdit && !_reviewingLaunch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    jobs = LocalJobs();
    jobs.addListener(_showStartedJobs);
    settings = AppSettings();
    changes = Listenable.merge([jobs, settings]);
    unawaited(jobs.initialize());
    unawaited(settings.initialize());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    jobs.removeListener(_showStartedJobs);
    jobs.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(jobs.refreshSavedAccess(jobs.visibleItems, force: true));
    }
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
        keepVideoMetadata: preferences.keepVideoMetadata,
        copyBeforeCompression: preferences.copyBeforeCompression,
        waitForCompletion: false,
        onComputer: onComputer,
        expectedReadyIds: selection.map((item) => item.id).toSet(),
        colorConversions: {
          if (!onComputer)
            for (final item in selection)
              item.id: ?item.sourceMedia?.text('colorConversion'),
        },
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

  Future<void> _retryWithoutMetadata(LocalItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Повторить без даты и GPS?'),
        content: Text(
          '${item.name}\nДата съёмки и геометка не попадут в новую копию. Это решение только для этого файла; общие настройки и остальные задания сохранятся.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Повторить без метаданных'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await jobs.retry(item, discardMetadata: true);
    }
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
              final allJobs = allItems
                  .where(
                    (item) =>
                        !isSelectionItem(item) && !item.excludedFromSelection,
                  )
                  .toList();
              final items = allItems
                  .where(
                    (item) => _section == 0
                        ? isSelectionItem(item)
                        : !isSelectionItem(item) &&
                              (_jobSection == 1
                                  ? item.phase == LocalPhase.saved
                                  : _jobSection == 2
                                  ? item.phase == LocalPhase.failed
                                  : item.phase != LocalPhase.saved &&
                                        item.phase != LocalPhase.failed &&
                                        item.phase != LocalPhase.cancelled &&
                                        item.phase != LocalPhase.skipped),
                  )
                  .toList();
              if (_section == 1) {
                items.sort(
                  (a, b) => _jobSection == 1
                      ? jobs.completedOrder(b).compareTo(jobs.completedOrder(a))
                      : (a.data['queueOrder'] as int? ?? 0).compareTo(
                          b.data['queueOrder'] as int? ?? 0,
                        ),
                );
              }
              final ready = items.where(
                (item) => item.phase == LocalPhase.ready,
              );
              final hasPhotos = ready.any((item) => item.mime == 'image/jpeg');
              final hasVideo = ready.any((item) => item.mime == 'video/mp4');
              final keepMetadata =
                  hasPhotos && keepPhotoMetadata ||
                  hasVideo && settings.value.keepVideoMetadata;
              return LayoutBuilder(
                builder: (context, size) {
                  final pinnedPick =
                      Theme.of(context).platform == TargetPlatform.android;
                  final horizontalPadding = size.maxWidth <= 750 ? 15.0 : 32.0;
                  final content = ListView(
                    key: PageStorageKey('workspace-$_section'),
                    padding: EdgeInsets.symmetric(
                      horizontal: size.maxWidth <= 750 ? 15 : 32,
                      vertical: 12,
                    ),
                    children: [
                      if (_section == 1)
                        _summary(
                          context,
                          jobs.queueItems.isNotEmpty
                              ? jobs.queueItems
                              : allJobs,
                        )
                      else ...[
                        const Text('Оригиналы останутся на месте.'),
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
                      if (_section == 1)
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              key: const Key('jobs-pending'),
                              label: Text(
                                'Очередь (${allJobs.where((job) => job.interrupted || job.phase == LocalPhase.review).length})',
                              ),
                              selected: _jobSection == 0,
                              onSelected: (_) =>
                                  setState(() => _jobSection = 0),
                            ),
                            ChoiceChip(
                              key: const Key('jobs-saved'),
                              label: Text(
                                'Готовые (${allJobs.where((job) => job.phase == LocalPhase.saved).length})',
                              ),
                              selected: _jobSection == 1,
                              onSelected: (_) =>
                                  setState(() => _jobSection = 1),
                            ),
                            ChoiceChip(
                              key: const Key('jobs-failed'),
                              label: Text(
                                'Не удалось (${allJobs.where((job) => job.phase == LocalPhase.failed).length})',
                              ),
                              selected: _jobSection == 2,
                              onSelected: (_) =>
                                  setState(() => _jobSection = 2),
                            ),
                          ],
                        ),
                      if (_section == 0 && jobs.queueRunning)
                        const Text(
                          'Очередь работает. Подтверждённые новые файлы добавятся в конец.',
                        ),
                      if (_section == 0 &&
                          allJobs.any((job) => job.phase == LocalPhase.failed))
                        TextButton.icon(
                          onPressed: () => setState(() {
                            _section = 1;
                            _jobSection = 2;
                          }),
                          icon: const Icon(Icons.error_outline),
                          label: Text(
                            'Не удалось (${allJobs.where((job) => job.phase == LocalPhase.failed).length})',
                          ),
                        ),
                      if (jobs.error case final error?) ...[
                        Semantics(liveRegion: true, child: Text(error)),
                        const SizedBox(height: 12),
                      ],
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          if (!pinnedPick) _pickButton(),
                          if (_section == 1)
                            TextButton.icon(
                              onPressed: jobs.canReadHistory ? _history : null,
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
                          if (jobs.canCancelSelection && _section == 0)
                            OutlinedButton(
                              onPressed: jobs.cancelSelection,
                              child: const Text('Отменить добавление'),
                            ),
                          if (_section == 1 &&
                              items
                                      .where((item) => item.canReviewOriginal)
                                      .length >
                                  1)
                            OutlinedButton(
                              onPressed: () => _reviewOriginals(
                                items
                                    .where((item) => item.canReviewOriginal)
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
                              : _section == 1 && _jobSection == 1
                              ? 'Сохранённых результатов пока нет.'
                              : _section == 1 && _jobSection == 2
                              ? 'Ошибок нет.'
                              : _section == 1
                              ? 'Пока нет заданий. Выберите файлы в разделе «Сжать».'
                              : 'JPEG · MP4',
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
                                  MediaQuery.textScalerOf(context).scale(14) <=
                                      20
                              ? 3
                              : bounds.maxWidth >= 650
                              ? 2
                              : 1;
                          final width =
                              (bounds.maxWidth - 12 * (columns - 1)) / columns;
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
                  );
                  return Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1192),
                      child: pinnedPick
                          ? Column(
                              children: [
                                Expanded(child: content),
                                DecoratedBox(
                                  key: const Key('pick-media-footer'),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      top: BorderSide(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .outlineVariant,
                                      ),
                                    ),
                                  ),
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: horizontalPadding,
                                      vertical: 12,
                                    ),
                                    child: SizedBox(
                                      width: double.infinity,
                                      child: _pickButton(pinned: true),
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : content,
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _pickButton({bool pinned = false}) => FilledButton.icon(
    key: const Key('pick-media'),
    onPressed: jobs.canSelect && settings.ready ? _pickMedia : null,
    style: pinned
        ? FilledButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          )
        : null,
    icon: const Icon(Icons.add),
    label: Text(_section == 1 ? 'Добавить файлы' : 'Выбрать файлы'),
  );

  Widget _computers(BuildContext context) => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      Text(
        jobs.pendingComputer != null
            ? 'Сопряжение не завершено. Сверьте подключение со спутником.'
            : jobs.computer != null
            ? 'Компьютер сохранён. Перед передачей проверим связь и доверие.'
            : 'Включите приём в спутнике Windows.',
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
      if (jobs.error case final error?)
        Semantics(liveRegion: true, child: Text(error)),
    ],
  );

  static String _eta(Duration remaining) {
    final seconds = remaining.inSeconds;
    return seconds >= 3600
        ? '${(seconds / 3600).ceil()} ч'
        : seconds >= 60
        ? '${(seconds / 60).ceil()} мин'
        : '${seconds.clamp(1, 59)} с';
  }

  Widget _summary(BuildContext context, List<LocalItem> items) {
    final overall = jobs.overallProgress;
    final saved = items.where((item) => item.phase == LocalPhase.saved);
    final failed = items
        .where((item) => item.phase == LocalPhase.failed)
        .length;
    final pending = items.where((item) => !item.processingTerminal).length;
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
            if (pending > 0 || failed > 0)
              Text('В работе и ожидании: $pending  ·  Не удалось: $failed'),
            if (jobs.queueItems.isNotEmpty) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: overall.fraction,
                minHeight: 8,
                semanticsLabel: overall.scope == QueueEstimateScope.pipeline
                    ? 'Общий прогресс очереди'
                    : overall.scope == QueueEstimateScope.encodingQueue
                    ? 'Сжатие видео в очереди'
                    : 'Сжатие текущего видео',
                semanticsValue: overall.fraction == null
                    ? null
                    : '${(overall.fraction! * 100).round()}%',
              ),
              const SizedBox(height: 8),
              Text(
                !jobs.queueRunning &&
                        jobs.queueItems.any((item) => !item.processingTerminal)
                    ? 'Очередь остановлена'
                    : overall.remaining == null
                    ? overall.stalled
                          ? 'Ожидаем прогресс'
                          : 'Оцениваем время'
                    : overall.remaining == Duration.zero
                    ? jobs.queueItems.every(
                            (item) => item.phase == LocalPhase.saved,
                          )
                          ? 'Очередь сохранена'
                          : 'Обработка завершена'
                    : '${overall.initial ? 'Начальная оценка · ' : ''}${overall.scope == QueueEstimateScope.pipeline
                          ? 'Осталось'
                          : overall.scope == QueueEstimateScope.encodingQueue
                          ? 'Сжатие очереди:'
                          : 'Сжатие видео:'} примерно ${_eta(overall.remaining!)}',
              ),
              if (jobs.queueRunning &&
                  overall.scope != QueueEstimateScope.pipeline)
                const Text('Проверка и сохранение — после сжатия.'),
              if (jobs.queueRunning) Text(jobs.progressStage),
            ],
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
        if (hasVideo)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Сохранить дату и GPS видео'),
            value: settings.value.keepVideoMetadata,
            onChanged: !canConfigure
                ? null
                : (value) => settings.save(
                    settings.value.copyWith(keepVideoMetadata: value),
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
            'Видео: MP4, AAC при наличии · ${settings.value.videoDestination.relative} · ${settings.value.videoDestination.volumeLabel}.',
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
    if (item.phase == LocalPhase.saved) {
      return SavedResultCard(
        key: ValueKey(item.id),
        item: item,
        jobs: jobs,
        onAction: (action) => unawaited(_savedAction(item, action)),
      );
    }
    final active = jobs.busy && jobs.activeId == item.id;
    final fileBusy = jobs.itemBusy(item);
    final status =
        !jobs.busy &&
            item.interrupted &&
            item.phase != LocalPhase.waiting &&
            item.phase != LocalPhase.cancelPending
        ? 'Требуется сверка'
        : switch (item.phase) {
            LocalPhase.checking =>
              jobs.copying(item) ? 'Создаём рабочую копию' : 'Читаем параметры',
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
                  : 'Не удалось завершить',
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
                  onLongPress: fileBusy || item.originalState == 'trashed'
                      ? null
                      : () => _viewMedia(item, original: true),
                  child: SelectionThumbnailView(
                    large: true,
                    store: jobs.thumbnails,
                    id: item.id,
                    name: item.name,
                    mime: item.mime,
                    digest: item.sourceSha256,
                    uri:
                        item.phase != LocalPhase.saved &&
                            item.data['sourcePreviewUri'] is String
                        ? item.data['sourcePreviewUri'] as String
                        : item.originalState == 'trashed'
                        ? item.savedUri
                        : item.uri,
                    revision: item.data['sourceRevision'] as String? ?? '',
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
                      ? "Видео · ${item.sourceMedia?.text('container') ?? 'MP4'}"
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
            if (item.phase == LocalPhase.saved && fileBusy)
              Text(LocalJobs.originalReason('file_in_use')),
            if (item.phase == LocalPhase.saved &&
                !item.canReviewOriginal &&
                item.originalState == null &&
                item.copyTrashState == null)
              const Text(
                'Нет подтверждённой копии или данных для проверки оригинала.',
              ),
            if (item.copyTrashState case final state?)
              Text(switch (state) {
                'trashed' => 'Сжатая копия в системной корзине',
                'pending' => 'Ожидаем ответ Android по сжатой копии',
                'denied' || 'kept' => 'Сжатая копия оставлена на месте',
                'blocked' => LocalJobs.originalReason(
                  item.data['copyTrashIssue'] as String?,
                ),
                _ =>
                  'Статус копии не подтверждён. Проверьте системную корзину.',
              }),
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
                    onPressed: fileBusy
                        ? null
                        : () => _viewMedia(item, original: true),
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Просмотр'),
                  ),
                if (item.canExclude)
                  TextButton(
                    onPressed: fileBusy ? null : () => jobs.exclude(item),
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
                    onPressed:
                        fileBusy || (item.needsSourceSelection && jobs.busy)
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
                if (item.canReconfigure)
                  TextButton(
                    onPressed: fileBusy
                        ? null
                        : () async {
                            await jobs.reconfigure(item);
                            if (mounted) setState(() => _section = 0);
                          },
                    child: const Text('Изменить параметры'),
                  ),
                if (item.phase == LocalPhase.failed &&
                    const {
                      'metadata_access',
                      'metadata_changed',
                      'metadata_unsupported',
                    }.contains(item.data['errorCode']))
                  TextButton(
                    onPressed: fileBusy
                        ? null
                        : () => _retryWithoutMetadata(item),
                    child: const Text('Повторить без даты и GPS'),
                  ),
                if (jobs.copying(item))
                  TextButton(
                    onPressed: jobs.copyCancelPending(item)
                        ? null
                        : () => jobs.cancelWorkingCopy(item),
                    child: Text(
                      jobs.copyCancelPending(item)
                          ? 'Отменяем копирование…'
                          : 'Отменить рабочую копию',
                    ),
                  ),
                if ((!jobs.busy ||
                        item.phase == LocalPhase.queued && !fileBusy) &&
                    item.canCancelItem)
                  TextButton(
                    onPressed: () => _confirmCancel(item),
                    child: const Text('Отменить задание'),
                  ),
                if (showResult) ...[
                  TextButton(
                    onPressed: fileBusy
                        ? null
                        : () => showMediaResult(context, item),
                    child: Semantics(
                      label: 'Параметры копии ${item.name}',
                      excludeSemantics: true,
                      child: const Text('Параметры копии'),
                    ),
                  ),
                  if (item.phase == LocalPhase.saved)
                    TextButton(
                      onPressed: fileBusy
                          ? null
                          : () => _viewMedia(item, compare: true),
                      child: const Text('Сравнить'),
                    ),
                  if (item.originalState != 'trashed')
                    TextButton(
                      onPressed: fileBusy
                          ? null
                          : () => _viewMedia(item, original: true),
                      child: const Text('Открыть исходник'),
                    ),
                  TextButton(
                    onPressed: fileBusy
                        ? null
                        : () => _viewMedia(item, original: false),
                    child: const Text('Открыть копию'),
                  ),
                ],
                if (item.canReviewOriginal)
                  TextButton(
                    onPressed: fileBusy ? null : () => _reviewOriginals([item]),
                    child: const Text('Удалить оригинал…'),
                  ),
                if (item.canTrashCopy)
                  TextButton(
                    key: ValueKey('trash-copy-${item.id}'),
                    onPressed: fileBusy ? null : () => _confirmTrashCopy(item),
                    child: const Text('В корзину сжатую копию'),
                  ),
                if (item.phase == LocalPhase.ready &&
                    item.data['requiresWorkingCopy'] == true)
                  TextButton(
                    onPressed: fileBusy
                        ? null
                        : () => _confirmWorkingCopy(item),
                    child: Text(
                      'Создать рабочую копию · ${item.sourceBytes == null ? 'размер неизвестен' : _bytes(item.sourceBytes!)}',
                    ),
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

  Future<void> _viewMedia(
    LocalItem item, {
    bool original = true,
    bool compare = false,
  }) async {
    final sources = await jobs.viewerSources(
      item,
      original: original || compare,
      copy: !original || compare,
    );
    if (!mounted || sources.isEmpty) return;
    await showMediaViewer(
      context,
      title: compare ? 'Сравнение' : item.name,
      sources: sources,
    );
    if (mounted && item.phase == LocalPhase.saved) {
      await jobs.refreshSavedAccess(jobs.visibleItems, force: true);
    }
  }

  Future<void> _savedAction(LocalItem item, SavedResultAction action) async {
    // A menu can outlive a permission change or a queue/trash update.
    final matches = jobs.items.where((entry) => entry.id == item.id);
    if (matches.isEmpty) return;
    item = matches.first;
    if (jobs.itemBusy(item)) return;
    switch (action) {
      case SavedResultAction.details:
        await showMediaResult(context, item);
      case SavedResultAction.compare:
      case SavedResultAction.original:
      case SavedResultAction.copy:
        await jobs.refreshSavedAccess([item], force: true);
        if (!mounted) return;
        final access = jobs.savedAccess(item);
        if (action == SavedResultAction.compare &&
                access.canCompare &&
                item.sourceSha256 != null &&
                item.data['resultSha256'] is String ||
            action == SavedResultAction.original &&
                access.original == SavedAccess.available ||
            action == SavedResultAction.copy &&
                access.copy == SavedAccess.available) {
          await _viewMedia(
            item,
            compare: action == SavedResultAction.compare,
            original: action != SavedResultAction.copy,
          );
        }
      case SavedResultAction.trashOriginal:
        if (item.canReviewOriginal) await _reviewOriginals([item]);
        await jobs.refreshSavedAccess(jobs.visibleItems, force: true);
      case SavedResultAction.trashCopy:
        if (item.canTrashCopy) await _confirmTrashCopy(item);
        await jobs.refreshSavedAccess(jobs.visibleItems, force: true);
      case SavedResultAction.refresh:
        await jobs.reconcileSavedTrash(item);
        await jobs.refreshSavedAccess(jobs.visibleItems, force: true);
      case SavedResultAction.hide:
        if (await jobs.setHistoryHidden({item.id}, true) && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Убрано из истории. Файлы сохранены.'),
              action: SnackBarAction(
                label: 'Отменить',
                onPressed: () =>
                    unawaited(jobs.setHistoryHidden({item.id}, false)),
              ),
            ),
          );
        }
    }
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

  Future<void> _confirmTrashCopy(LocalItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('В корзину сжатую копию?'),
        content: Text(
          '${item.savedName ?? item.name}\n${item.location ?? item.savedUri}\n\n'
          'Если оригинал недоступен и других копий нет, это может быть единственный оставшийся экземпляр. '
          'Выбранная копия попадёт в системную корзину Android с ограниченным сроком восстановления. '
          'Оригинал и другие копии останутся на месте.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Оставить'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('В корзину эту копию'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await jobs.trashCopy(item);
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
                          chosen.length >= 2000 && !selected.contains(item.id)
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
                  if (chosen.length >= 2000)
                    const Text(
                      'В одном системном запросе — до 2000 файлов. Остальные можно выбрать следующим действием.',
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
                        child: const Text('В корзину'),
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

  Future<void> _confirmWorkingCopy(LocalItem item) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Создать рабочую копию?'),
        content: Text(
          '${item.name}\n${item.sourceBytes == null ? 'Размер неизвестен: Android проверит свободное место во время получения.' : 'Понадобится ${_bytes(item.sourceBytes!)} и резерв для результата.'}\nПрямое чтение этого источника недоступно. После получения можно проверить параметры и подтвердить сжатие. Исходник останется.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Создать копию'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await jobs.prepareWorkingCopy(item);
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
      hidden: jobs.hiddenItems,
    );
    if (!mounted) return;
    switch (action) {
      case HistoryAction.clear:
        await jobs.clearHistory(ids);
      case HistoryAction.restore:
        final selected = await showHistoryArchive(context, jobs.hiddenItems);
        if (selected != null) await jobs.setHistoryHidden(selected, false);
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
      title: const Text('Новый компьютер'),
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
