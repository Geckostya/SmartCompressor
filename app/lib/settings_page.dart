import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_settings.dart';
import 'destination_dialog.dart';
import 'history_dialogs.dart';
import 'local_jobs.dart';
import 'media_profile_choice.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    required this.jobs,
    this.embedded = false,
  });

  final AppSettings settings;
  final LocalJobs jobs;
  final bool embedded;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
  // Keep multiline labels inside the rounded border at accessibility sizes.
  static final _actionStyle = OutlinedButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
  );
  Map<String, Object?>? info;
  String? infoError;
  bool loadingInfo = true;
  bool nativeAction = false;
  int refresh = 0;
  late final Listenable changes;

  @override
  void initState() {
    super.initState();
    changes = Listenable.merge([widget.settings, widget.jobs]);
    WidgetsBinding.instance.addObserver(this);
    _refreshInfo();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshInfo();
  }

  Future<void> _refreshInfo() async {
    final current = ++refresh;
    setState(() => loadingInfo = true);
    try {
      final value = await AppSettings.channel.invokeMapMethod<String, Object?>(
        'settingsInfo',
      );
      if (!mounted || current != refresh) return;
      setState(() {
        info = value;
        infoError = value == null ? 'Сведения Android недоступны.' : null;
        loadingInfo = false;
      });
    } on Object {
      if (!mounted || current != refresh) return;
      setState(() {
        info = null;
        infoError = 'Не удалось обновить сведения Android. Повторите.';
        loadingInfo = false;
      });
    }
  }

  Future<void> _native(String method) async {
    if (nativeAction) return;
    setState(() => nativeAction = true);
    try {
      await AppSettings.channel.invokeMethod<Object?>(method);
      await _refreshInfo();
    } on PlatformException catch (failure) {
      _message(failure.message ?? 'Android не смог открыть настройки.');
    } on MissingPluginException {
      _message('Системные настройки доступны на Android.');
    } finally {
      if (mounted) setState(() => nativeAction = false);
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _destination(bool photo) async {
    final settings = widget.settings;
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

  Future<void> _reset() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Сбросить настройки сжатия?'),
        content: Text(
          'Выберем «Качество» и сохранение даты и геометки фото/видео для новых запусков. Рабочую копию по умолчанию выключим. Задания, сопряжение и медиа сохранятся. Фото: ${widget.settings.value.photoDestination.relative}; видео: ${widget.settings.value.videoDestination.relative}.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Сбросить настройки'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await widget.settings.save(
      widget.settings.value.copyWith(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: true,
        keepVideoMetadata: true,
        copyBeforeCompression: false,
      ),
      reset: true,
    );
  }

  Future<void> _clean() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Очистить временные файлы?'),
        content: const Text(
          'Уберём рабочие файлы завершённых заданий. Исходники, сохранённые '
          'копии, история и данные для продолжения незавершённой работы останутся.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Очистить временные файлы'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final result = await widget.jobs.cleanCompletedTemporaryFiles();
    if (result == null) {
      _message(widget.jobs.error ?? 'Дождитесь завершения текущей операции.');
    } else if (result.failed > 0) {
      _message(
        'Не удалось очистить рабочих папок: ${result.failed}. Освободите место или восстановите доступ и повторите.',
      );
    } else {
      _message('Временные файлы завершённых заданий очищены.');
    }
    await _refreshInfo();
  }

  Future<void> _history() async {
    final jobs = widget.jobs;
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
        if (jobs.error != null) _message(jobs.error!);
      case HistoryAction.restore:
        final selected = await showHistoryArchive(context, jobs.hiddenItems);
        if (selected != null) await jobs.setHistoryHidden(selected, false);
      case HistoryAction.report:
        final report = await jobs.diagnosticReport();
        if (report != null && mounted) {
          await showDiagnosticReport(context, report);
        } else if (jobs.error != null) {
          _message(jobs.error!);
        }
      case null:
        break;
    }
  }

  Widget _section(String title, IconData icon, List<Widget> children) => Card(
    key: ValueKey('settings-$title'),
    margin: const EdgeInsets.only(bottom: 18),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          ...children,
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: widget.embedded ? null : AppBar(title: const Text('Настройки')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: changes,
        builder: (context, _) {
          final settings = widget.settings;
          final jobs = widget.jobs;
          final version = info?['versionName'];
          final code = info?['versionCode'];
          final sdk = info?['androidSdk'];
          final free = info?['freeBytes'];
          final enabled = info?['notifications'];
          return LayoutBuilder(
            builder: (context, size) => Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1192),
                child: ListView(
                  key: const Key('settings-list'),
                  padding: EdgeInsets.symmetric(
                    horizontal: size.maxWidth <= 750 ? 15 : 32,
                    vertical: 12,
                  ),
                  children: [
                    SizedBox(
                      height: 4,
                      child: settings.working
                          ? const LinearProgressIndicator(
                              semanticsLabel: 'Читаем или пишем настройки',
                            )
                          : null,
                    ),
                    _section('Сжатие', Icons.tune, [
                      const Text('По умолчанию для новых заданий.'),
                      const SizedBox(height: 18),
                      MediaProfileChoice(
                        photo: true,
                        compact: settings.value.photoCompact,
                        onChanged: settings.canEdit
                            ? (value) => settings.save(
                                settings.value.copyWith(photoCompact: value),
                              )
                            : null,
                      ),
                      const Divider(height: 36),
                      MediaProfileChoice(
                        photo: false,
                        compact: settings.value.videoCompact,
                        onChanged: settings.canEdit
                            ? (value) => settings.save(
                                settings.value.copyWith(videoCompact: value),
                              )
                            : null,
                      ),
                      const Divider(height: 36),
                      SwitchListTile(
                        key: const Key('default-photo-metadata'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Сохранять дату и геометку JPEG'),
                        value: settings.value.keepPhotoMetadata,
                        onChanged: settings.canEdit
                            ? (value) => settings.save(
                                settings.value.copyWith(
                                  keepPhotoMetadata: value,
                                ),
                              )
                            : null,
                      ),
                      SwitchListTile(
                        key: const Key('default-video-metadata'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Сохранять дату и геометку видео'),
                        value: settings.value.keepVideoMetadata,
                        onChanged: settings.canEdit
                            ? (value) => settings.save(
                                settings.value.copyWith(
                                  keepVideoMetadata: value,
                                ),
                              )
                            : null,
                      ),
                      SwitchListTile(
                        key: const Key('working-copy'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Создавать рабочую копию перед сжатием',
                        ),
                        subtitle: const Text(
                          'Занимает дополнительное место. Для неподдерживаемого прямого доступа предложим копию отдельно.',
                        ),
                        value: settings.value.copyBeforeCompression,
                        onChanged: settings.canEdit
                            ? (value) => settings.save(
                                settings.value.copyWith(
                                  copyBeforeCompression: value,
                                ),
                              )
                            : null,
                      ),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('О качестве и метаданных'),
                        children: const [
                          Text(
                            '«Качество» сохраняет больше деталей; «Меньший файл» сжимает сильнее. Размер и качество зависят от исходника.',
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Дату и геометку можно сохранить только на телефоне. На ПК они удаляются; другие EXIF не переносятся. Активные задания сохраняют прежний профиль.',
                          ),
                        ],
                      ),
                      if (settings.error case final failure?)
                        Semantics(liveRegion: true, child: Text(failure)),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          if (!settings.ready)
                            TextButton(
                              onPressed: settings.working
                                  ? null
                                  : settings.initialize,
                              child: const Text('Повторить чтение настроек'),
                            ),
                          TextButton(
                            onPressed: settings.working ? null : _reset,
                            child: const Text('Сбросить настройки сжатия'),
                          ),
                        ],
                      ),
                    ]),
                    _section('Сохранение', Icons.folder_outlined, [
                      if (sdk is int && sdk >= 31)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Системный доступ к управлению медиа',
                          ),
                          subtitle: Text(
                            info?['canManageMedia'] == true
                                ? 'Включён. Оригиналы перемещаются только по вашему действию.'
                                : 'Необязательно. Без него Android подтверждает корзину обычным запросом.',
                          ),
                          trailing: const Icon(Icons.open_in_new),
                          onTap: nativeAction
                              ? null
                              : () => _native('openManageMediaSettings'),
                        ),
                      Text(
                        'Фото',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        '${settings.value.photoDestination.relative} · ${settings.value.photoDestination.volumeLabel}',
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          style: _actionStyle,
                          onPressed: settings.canEdit
                              ? () => _destination(true)
                              : null,
                          icon: const Icon(Icons.folder_open),
                          label: const Text('Место для фото'),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        'Видео',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        '${settings.value.videoDestination.relative} · ${settings.value.videoDestination.volumeLabel}',
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          style: _actionStyle,
                          onPressed: settings.canEdit
                              ? () => _destination(false)
                              : null,
                          icon: const Icon(Icons.folder_open),
                          label: const Text('Место для видео'),
                        ),
                      ),
                      const Divider(height: 36),
                      Text(
                        free is int
                            ? 'Внутренняя память: свободно ${(free / (1024 * 1024)).floor()} МиБ'
                            : 'Свободное место во внутренней памяти неизвестно',
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: loadingInfo ? null : _refreshInfo,
                          child: const Text('Обновить свободное место'),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          style: _actionStyle,
                          key: const Key('clean-completed-temporary'),
                          onPressed:
                              !jobs.busy &&
                                  jobs.canReadHistory &&
                                  jobs.cleanableTemporaryJobs > 0
                              ? _clean
                              : null,
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: const Text('Очистить временные файлы'),
                        ),
                      ),
                      if (jobs.busy)
                        const Text(
                          'Очистка доступна после завершения текущей операции.',
                        ),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Что хранится на телефоне'),
                        children: const [
                          Text(
                            'Копии сохраняются в системную галерею. Облако и SAF-папки как место результата пока не поддерживаются.',
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Для проверки нужны рабочие копии исходников; для результата — дополнительное место. Очистка сохраняет оригиналы, опубликованные копии, историю и незавершённые задания.',
                          ),
                        ],
                      ),
                    ]),
                    _section('Доступ Android', Icons.security_outlined, [
                      Text(
                        enabled is bool
                            ? 'Уведомления о прогрессе: ${enabled ? 'разрешены' : 'выключены'}'
                            : 'Уведомления о прогрессе: неизвестно',
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          OutlinedButton(
                            style: _actionStyle,
                            onPressed: nativeAction
                                ? null
                                : () => _native('configureNotifications'),
                            child: const Text('Уведомления Android'),
                          ),
                          OutlinedButton(
                            style: _actionStyle,
                            onPressed: nativeAction
                                ? null
                                : () => _native('openAppSettings'),
                            child: const Text('Разрешения Android'),
                          ),
                        ],
                      ),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Когда нужен доступ'),
                        children: const [
                          Text(
                            'Файлы выбираете вы в галерее или системном окне. После отзыва доступа выберите исходник снова. Уведомления запрашиваются отдельно; без них прогресс остаётся в приложении.',
                          ),
                        ],
                      ),
                    ]),
                    _section('Помощь и диагностика', Icons.help_outline, [
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Оригиналы и восстановление'),
                        children: const [
                          Text(
                            'Оригиналы остаются на месте. Удаление доступно отдельно после проверки сохранённой копии, через системную корзину Android; время хранения задаёт система.',
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Прогресс и готовые копии находятся в «Заданиях». «Готово на ПК» ещё не означает сохранение на телефоне. При прерывании откройте задание и выполните сверку; не удаляйте рабочие файлы до её завершения.',
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Если результат потерял геометку, остановите работу и передайте отчёт диагностики без исходных медиа.',
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        version is String && code is int
                            ? 'Версия $version ($code)${sdk is int ? ' · Android API $sdk' : ''}'
                            : 'Версия установленного приложения неизвестна',
                      ),
                      if (loadingInfo)
                        const LinearProgressIndicator(
                          semanticsLabel: 'Читаем сведения Android',
                        ),
                      if (infoError case final failure?)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(liveRegion: true, child: Text(failure)),
                            TextButton(
                              onPressed: loadingInfo ? null : _refreshInfo,
                              child: const Text('Повторить чтение сведений'),
                            ),
                          ],
                        ),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          OutlinedButton(
                            style: _actionStyle,
                            onPressed: jobs.canReadHistory ? _history : null,
                            child: const Text('История и диагностика'),
                          ),
                        ],
                      ),
                    ]),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}
