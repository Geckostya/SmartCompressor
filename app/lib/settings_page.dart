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
        title: const Text('Сбросить профиль по умолчанию?'),
        content: Text(
          'Выберем «Качество» отдельно для фото и видео и удаление даты и геометки JPEG для новых запусков. Задания, сопряжение и медиа сохранятся. Фото: ${widget.settings.value.photoDestination.relative}; видео: ${widget.settings.value.videoDestination.relative}.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Сбросить профиль'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await widget.settings.save(
      widget.settings.value.copyWith(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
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
    );
    if (!mounted) return;
    switch (action) {
      case HistoryAction.clear:
        await jobs.clearHistory(ids);
        if (jobs.error != null) _message(jobs.error!);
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

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleMedium),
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
                    _heading('Профиль по умолчанию'),
                    const Text(
                      'Изменения действуют на новые запуски. '
                      'Уже запущенные задания сохраняют свой профиль.',
                    ),
                    const SizedBox(height: 8),
                    if (settings.working)
                      const LinearProgressIndicator(
                        semanticsLabel: 'Сохраняем или читаем настройки',
                      ),
                    MediaProfileChoice(
                      photo: true,
                      compact: settings.value.photoCompact,
                      onChanged: settings.canEdit
                          ? (value) => settings.save(
                              settings.value.copyWith(photoCompact: value),
                            )
                          : null,
                    ),
                    const SizedBox(height: 18),
                    MediaProfileChoice(
                      photo: false,
                      compact: settings.value.videoCompact,
                      onChanged: settings.canEdit
                          ? (value) => settings.save(
                              settings.value.copyWith(videoCompact: value),
                            )
                          : null,
                    ),
                    SwitchListTile(
                      key: const Key('default-photo-metadata'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Сохранять доступные дату и геометку JPEG',
                      ),
                      value: settings.value.keepPhotoMetadata,
                      onChanged: settings.canEdit
                          ? (value) => settings.save(
                              settings.value.copyWith(keepPhotoMetadata: value),
                            )
                          : null,
                    ),
                    const Text(
                      'Сжатие с потерями. Другие EXIF не переносятся. '
                      'Профиль ПК требует удалить дату и геометку JPEG.',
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
                          child: const Text('Сбросить профиль по умолчанию'),
                        ),
                      ],
                    ),
                    _heading('Хранение'),
                    Text(
                      'Фото: ${settings.value.photoDestination.relative} · ${settings.value.photoDestination.volumeLabel}',
                    ),
                    Text(
                      'Видео: ${settings.value.videoDestination.relative} · ${settings.value.videoDestination.volumeLabel}',
                    ),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        OutlinedButton(
                          onPressed: settings.canEdit
                              ? () => _destination(true)
                              : null,
                          child: const Text('Место для фото'),
                        ),
                        OutlinedButton(
                          onPressed: settings.canEdit
                              ? () => _destination(false)
                              : null,
                          child: const Text('Место для видео'),
                        ),
                      ],
                    ),
                    Text(
                      free is int
                          ? 'Свободно во внутреннем хранилище: ${(free / (1024 * 1024)).floor()} МиБ'
                          : 'Свободное место пока неизвестно',
                    ),
                    const Text(
                      'Копии сохраняются в системные альбомы. Экспорт в SAF-папки и облако пока не поддерживается. '
                      'Завершённые рабочие файлы удаляются автоматически; '
                      'при ошибке очистку можно повторить здесь.',
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(
                        key: const Key('clean-completed-temporary'),
                        onPressed:
                            !jobs.busy &&
                                jobs.canReadHistory &&
                                jobs.cleanableTemporaryJobs > 0
                            ? _clean
                            : null,
                        child: const Text('Очистить временные файлы'),
                      ),
                    ),
                    if (jobs.busy)
                      const Text(
                        'Очистка доступна после завершения текущей операции.',
                      ),
                    _heading('Разрешения'),
                    const Text(
                      'Доступ выдаётся только к выбранным файлам через окно '
                      'Android. Если доступ потерян, выберите исходник заново. '
                      'Удаление оригиналов запрашивается отдельно.',
                    ),
                    Text(
                      enabled is bool
                          ? 'Разрешение уведомлений: ${enabled ? 'включено' : 'выключено'}'
                          : 'Разрешение уведомлений: неизвестно',
                    ),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        OutlinedButton(
                          onPressed: nativeAction
                              ? null
                              : () => _native('configureNotifications'),
                          child: const Text('Уведомления Android'),
                        ),
                        OutlinedButton(
                          onPressed: nativeAction
                              ? null
                              : () => _native('openAppSettings'),
                          child: const Text('Разрешения Android'),
                        ),
                      ],
                    ),
                    _heading('Помощь'),
                    const Text(
                      'На телефоне можно сжимать без сети. Для ПК включите '
                      'приём в спутнике и добавьте приглашение в «Компьютер». '
                      'Готовность на ПК ещё не означает сохранение на телефоне.',
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'После прерывания откройте очередь и выберите '
                      '«Сверить и продолжить» или показанный повтор. '
                      'Приложение проверит прежнюю попытку. При ошибке сохранения можно изменить место для готовой копии без повторного сжатия. Если исход прежней публикации неизвестен, подключите старый накопитель для сверки.',
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Исходники остаются. После проверки сохранённой копии '
                      'можно отдельно запросить корзину Android. '
                      'Срок хранения задаёт система.',
                    ),
                    _heading('Версия и диагностика'),
                    Text(
                      version is String && code is int
                          ? 'Версия $version ($code)${sdk is int ? ' · Android API $sdk' : ''}'
                          : 'Версия установленного приложения неизвестна',
                    ),
                    const Text(
                      'Эта версия работает без оплаты и подписки. '
                      'Оба маршрута доступны бесплатно.',
                    ),
                    if (loadingInfo)
                      const LinearProgressIndicator(
                        semanticsLabel: 'Читаем сведения Android',
                      ),
                    if (infoError case final failure?)
                      Semantics(liveRegion: true, child: Text(failure)),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        TextButton(
                          onPressed: _refreshInfo,
                          child: const Text('Обновить сведения'),
                        ),
                        OutlinedButton(
                          onPressed: jobs.canReadHistory ? _history : null,
                          child: const Text('История и диагностика'),
                        ),
                      ],
                    ),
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
