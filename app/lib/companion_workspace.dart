import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'companion_client.dart' show isCompanionLanAddress;
import 'companion_server.dart';
import 'history_dialogs.dart';
import 'workspace_navigation.dart';
import 'device_identity_dialogs.dart';
import 'companion_storage.dart';
import 'companion_recovery_hint.dart';
import 'companion_storage_page.dart';
import 'selection_thumbnails.dart';
import 'selection_thumbnail_view.dart';
import 'media_viewer.dart';

String _size(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(2)} МиБ';

String _modified(int seconds) {
  if (seconds <= 0 || seconds > 253402300799) return 'Дата неизвестна';
  final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
  return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
}

class CompanionEntry extends StatefulWidget {
  const CompanionEntry({super.key, this.storage});
  final CompanionStorage? storage;

  @override
  State<CompanionEntry> createState() => _CompanionEntryState();
}

class _CompanionEntryState extends State<CompanionEntry> {
  static const _window = MethodChannel('smartcompressor/window');
  late final AppLifecycleListener _lifecycle;
  late final CompanionStorage _storage;
  CompanionServer? get _server => _storage.server;
  late final _thumbnails = SelectionThumbnails(
    load: (id, digest) async => _server?.jobThumbnail(id, digest),
  );
  bool? _powerApplied;
  bool _powerUpdating = false;
  Map<String, String>? _addresses;
  String? _address;
  String? _message;
  bool _busy = false;
  bool _exitPending = false;
  int _section = 0;

  Future<void> _previewJob(Json job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final file = await _server?.jobPreviewFile(
        job['id'] as String,
        job['sha256'] as String,
      );
      if (file == null) throw StateError('Файл уже недоступен или изменился.');
      if (!mounted) return;
      await showMediaViewer(
        context,
        title: job['displayName'] as String? ?? 'Просмотр',
        sources: [
          ViewerSource(
            uri: file.absolute.uri.toString(),
            label: 'Файл на ПК',
            mime: job['mime'] as String,
            worker: _storage.worker,
            external: () =>
                const MethodChannel('smartcompressor/companion')
                    .invokeMethod<void>('previewMedia', file.absolute.path),
          ),
        ],
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось открыть файл. Проверьте его наличие и приложение просмотра JPEG/MP4.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _storage = widget.storage ?? CompanionStorage.windows();
    _storage.addListener(_storageChanged);
    unawaited(_storage.initialize());
    _lifecycle = AppLifecycleListener(onExitRequested: _requestExit);
    _window.setMethodCallHandler((call) async {
      if (call.method != 'requestClose') throw MissingPluginException();
      return await _requestExit() == AppExitResponse.exit;
    });
    unawaited(_scan());
  }

  @override
  void dispose() {
    _thumbnails.dispose();
    _window.setMethodCallHandler(null);
    _lifecycle.dispose();
    _storage.removeListener(_storageChanged);
    if (widget.storage == null) _storage.dispose();
    unawaited(
      const MethodChannel('smartcompressor/companion')
          .invokeMethod<void>('setKeepAwake', false)
          .catchError((_) {}),
    );
    super.dispose();
  }

  Future<AppExitResponse> _requestExit() async {
    if (_exitPending || _busy || _storage.busy) return AppExitResponse.cancel;
    final server = _server;
    if (server == null) return AppExitResponse.exit;

    _exitPending = true;
    try {
      if (server.online || server.hasActiveWork) {
        final confirmed = await confirmCompanionExit(context);
        if (confirmed != true || !mounted) return AppExitResponse.cancel;
      }
      setState(() => _busy = true);
      try {
        await _storage.close();
      } catch (error) {
        debugPrint('Companion shutdown: ${error.runtimeType}');
      }
      return AppExitResponse.exit;
    } finally {
      _exitPending = false;
    }
  }

  Future<void> _scan() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final addresses = {
        for (final adapter in interfaces)
          for (final ip in adapter.addresses.where(isCompanionLanAddress))
            ip.address: adapter.name,
      };
      if (!mounted) return;
      setState(() {
        _addresses = addresses;
        _address = addresses.containsKey(_address)
            ? _address
            : addresses.length == 1
            ? addresses.keys.first
            : null;
      });
    } on SocketException {
      if (mounted) setState(() => _addresses = {});
    }
  }

  Future<void> _toggle() async {
    final ip = _address;
    if (ip == null || _busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final server = _receiver();
      if (server.online) {
        await server.stop();
      } else {
        await server.start(InternetAddress(ip), port: companionPort);
      }
    } catch (_) {
      _message = 'Приём не запустился. Проверьте сеть, доступ к хранилищу и другую копию спутника.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  CompanionServer _receiver() =>
      _server ?? (throw StateError('Сначала выберите и откройте хранилище.'));

  void _storageChanged() {
    if (mounted) setState(() {});
    unawaited(_syncPower());
  }

  Future<void> _syncPower() async {
    if (_powerUpdating || !mounted) return;
    _powerUpdating = true;
    try {
      while (mounted) {
        final desired =
            _storage.value.keepAwake && (_server?.hasActiveWork ?? false);
        if (_powerApplied == desired) break;
        await const MethodChannel('smartcompressor/companion')
            .invokeMethod<bool>('setKeepAwake', desired);
        _powerApplied = desired;
      }
    } on PlatformException {
      if (mounted) {
        setState(
          () => _message = 'Windows не подтвердил запрет автоматического сна. Проверьте параметры питания.',
        );
      }
    } on MissingPluginException {
      // Only the Windows runner owns system power management.
    } finally {
      _powerUpdating = false;
    }
  }

  Future<void> _storagePage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CompanionStoragePage(storage: _storage),
      ),
    );
  }

  Future<void> _loadStorage() async {
    if (_storage.needsSetup) {
      await _storagePage();
      return;
    }
    await _storage.reopen();
  }

  Future<void> _toggleNewJobs() async {
    final server = _server!;
    _message = null;
    try {
      await server.acceptNew(!server.acceptingNew);
    } on FileSystemException {
      if (mounted) {
        setState(() => _message = 'Не удалось сохранить режим приёма заданий.');
      }
    }
  }

  Future<void> _history() async {
    if (_server?.storageLoaded != true) await _loadStorage();
    final server = _server;
    if (server == null || !server.storageLoaded) return;
    final ids = server.clearableHistory;
    if (!mounted) return;
    final action = await showHistoryTools(context, ids.length);
    if (!mounted || _busy) return;
    try {
      switch (action) {
        case HistoryAction.clear:
          server.clearHistory(ids);
        case HistoryAction.report:
          final report = await server.diagnosticReport();
          if (mounted) await showDiagnosticReport(context, report);
        case HistoryAction
            .restore: // Local Android archive is not offered here.
        case null:
          break;
      }
    } on FileSystemException {
      if (mounted) setState(() => _message = 'Журнал заданий недоступен.');
    } on FormatException {
      if (mounted) {
        setState(() => _message = 'Не удалось прочитать журнал заданий.');
      }
    }
  }

  Future<void> _clearResult(Json job) async {
    final id = job['id'] as String;
    final delivered = job['state'] == 'delivered';
    final bytes = job['retainedBytes'] as int;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          delivered
              ? 'Очистить доставленную копию?'
              : 'Очистить недоставленную копию?',
        ),
        content: Text(
          '${id.substring(0, 8)} · ${_size(bytes)}\n\n'
          '${delivered ? 'Подтверждение доставки останется в журнале.' : 'Вернуть эту копию с ПК больше не получится. Для нового результата понадобится исходник и повторное сжатие.'}',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Оставить копию'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Очистить на ПК'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;
    try {
      _server!.clearResult(id);
      setState(() => _message = 'Копия удалена из хранилища ПК.');
    } on StateError catch (error) {
      setState(() => _message = error.message);
    } on FileSystemException {
      setState(
        () => _message =
            'Очистка не завершилась. Проверьте доступ к папке и повторите.',
      );
    }
  }

  Future<void> _cancelJob(Json job) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Отменить задание на ПК?'),
        content: Text(
          '${(job['id'] as String).substring(0, 8)}\n\n'
          'Приём, обработка и возврат этого задания будут остановлены. '
          'Чтобы запустить задание заново, понадобится исходник.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Продолжить задание'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отменить на ПК'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      final result = await _server!.cancelJob(job['id'] as String);
      if (mounted) {
        setState(
          () => _message = result['state'] == 'delivered'
              ? 'Телефон подтвердил сохранение копии.'
              : 'Задание отменено на ПК.',
        );
      }
    } on StateError catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on FileSystemException {
      if (mounted) {
        setState(
          () => _message =
              'Не удалось записать отмену. Проверьте хранилище и повторите.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename() async {
    if (_busy) return;
    if (_server?.storageLoaded != true) await _loadStorage();
    final server = _server;
    if (server == null || !server.storageLoaded || !mounted) return;
    final name = await editDeviceName(
      context,
      title: 'Имя этого компьютера',
      initial: server.computerName,
    );
    if (name == null || !mounted || _busy) return;
    try {
      await server.renameComputer(name);
      if (!mounted) return;
      setState(
        () => _message =
            'Имя сохранено. Для подключения скопируйте новое приглашение.',
      );
    } on FileSystemException {
      if (!mounted) return;
      setState(
        () => _message = 'Имя не сохранено. Проверьте доступ к хранилищу.',
      );
    } on StateError {
      if (!mounted) return;
      setState(
        () => _message = 'Хранилище недоступно. Откройте его и повторите.',
      );
    }
  }

  Future<void> _copy() async {
    final code = _server!.invite();
    try {
      await Clipboard.setData(ClipboardData(text: code));
      if (mounted) {
        setState(
          () => _message = 'Приглашение скопировано. Вставьте его на телефоне в течение 5 минут.',
        );
      }
    } on PlatformException {
      if (mounted) {
        setState(
          () => _message =
              'Не удалось скопировать приглашение. Повторите попытку.',
        );
      }
    }
  }

  Future<void> _revoke() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отозвать доступ телефона?'),
        content: const Text(
          'Приём будет выключен. Для следующего подключения понадобится новое приглашение. '
          'Копии на ПК можно очистить отдельно.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отозвать'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await _server!.revoke();
      _message = 'Доступ телефона отозван.';
    } catch (_) {
      _message = 'Не удалось записать отзыв доступа. Приём остановлен.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final online = _server?.online == true;
    final paired = _server?.paired == true;
    final storageLoaded = _server?.storageLoaded == true;
    final addresses = _addresses;
    final jobs = _server?.visibleJobs ?? const <Json>[];
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Спутник SmartCompressor')),
      body: WorkspaceNavigation(
        selectedIndex: _section,
        onSelected: (index) => setState(() => _section = index),
        labels: const ['Обзор', 'Задания', 'Устройства', 'Хранилище'],
        icons: const [
          Icons.home_outlined,
          Icons.view_list_outlined,
          Icons.devices_outlined,
          Icons.folder_outlined,
        ],
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, size) => Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1192),
                child: ListView(
                  key: PageStorageKey('companion-$_section'),
                  padding: EdgeInsets.symmetric(
                    horizontal: size.maxWidth <= 750 ? 15 : 32,
                    vertical: 12,
                  ),
                  children: [
                    if (_section == 0 || _section == 2) ...[
                      Text(
                        _section == 0 ? 'Обзор' : 'Подключение телефона',
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      if (_section == 2 && storageLoaded) ...[
                        DeviceIdentityDetails(
                          computerName: _server!.computerName,
                          phoneName: _server!.phoneName,
                          certificateDigest: _server!.certificateDigest,
                          pairingId: _server!.pairingId,
                        ),
                        const SizedBox(height: 12),
                      ],
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          online
                              ? paired
                                    ? 'Телефон подключён · ${_server!.address!.authority}'
                                    : 'Приём включён · ${_server!.address!.authority}'
                              : paired
                              ? 'Приём выключен · телефон сохранён'
                              : 'Приём выключен',
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (_section == 0) ...[
                        if (addresses == null)
                          const LinearProgressIndicator(
                            semanticsLabel: 'Проверяем сетевые подключения',
                          )
                        else if (addresses.isEmpty)
                          const Text('Подключите компьютер к локальной сети.')
                        else
                          DropdownButtonFormField<String>(
                            key: ValueKey(_address),
                            initialValue: _address,
                            decoration: const InputDecoration(
                              labelText: 'Сетевой адрес',
                            ),
                            isExpanded: true,
                            items: addresses.entries
                                .map(
                                  (entry) => DropdownMenuItem(
                                    value: entry.key,
                                    child: Text(
                                      '${entry.key} · ${entry.value}',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: online || _busy
                                ? null
                                : (value) => setState(() => _address = value),
                          ),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          if (_section == 0)
                            FilledButton.icon(
                              onPressed:
                                  _busy ||
                                      _storage.busy ||
                                      _address == null ||
                                      !storageLoaded
                                  ? null
                                  : _toggle,
                              icon: Icon(
                                online ? Icons.stop_outlined : Icons.play_arrow,
                              ),
                              label: Text(
                                online ? 'Выключить приём' : 'Включить приём',
                              ),
                            ),
                          if (_section == 2)
                            TextButton.icon(
                              onPressed: _busy ? null : _rename,
                              icon: const Icon(Icons.edit_outlined),
                              label: const Text('Имя компьютера'),
                            ),
                          if (_section == 2 && online && !paired)
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _copy,
                              icon: const Icon(Icons.copy),
                              label: const Text('Скопировать приглашение'),
                            ),
                          if (_section == 2 && paired)
                            OutlinedButton(
                              onPressed: _busy ? null : _revoke,
                              child: const Text('Отозвать доступ'),
                            ),
                          if (_section == 0 && !online)
                            TextButton(
                              onPressed: _busy ? null : _scan,
                              child: const Text('Обновить адреса'),
                            ),
                        ],
                      ),
                      if (_section == 2 && !online)
                        const Text(
                          'Включите приём в разделе «Обзор», '
                          'чтобы создать приглашение.',
                        ),
                      if (_section == 0) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Выбирайте файлы на телефоне. Здесь видны '
                          'приём, обработка и возврат копий.',
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => setState(() => _section = 1),
                            icon: const Icon(Icons.view_list_outlined),
                            label: Text('Задания: ${jobs.length}'),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => setState(() => _section = 2),
                            icon: const Icon(Icons.devices_outlined),
                            label: const Text(
                              'Подключить или проверить телефон',
                            ),
                          ),
                        ),
                        if (_storage.needsSetup || _storage.error != null)
                          TextButton(
                            onPressed: () => setState(() => _section = 3),
                            child: const Text('Настроить хранилище для приёма'),
                          ),
                      ],
                    ],
                    if (_busy) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(
                        semanticsLabel: 'Меняем состояние приёма',
                      ),
                    ],
                    if (_message case final message?) ...[
                      const SizedBox(height: 12),
                      Semantics(liveRegion: true, child: Text(message)),
                    ],
                    const SizedBox(height: 18),
                    if (_section == 3) ...[
                      Text(
                        'Хранилище ПК',
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 8),
                      SelectableText(_storage.value.root),
                      if (_storage.needsSetup)
                        const Text(
                          'Перед включением приёма выберите рабочую папку.',
                        ),
                      if (_storage.error != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(_storage.error!),
                        ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _busy || _storage.busy
                              ? null
                              : _storagePage,
                          icon: const Icon(Icons.folder_outlined),
                          label: const Text('Хранилище и работа ПК'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (storageLoaded) ...[
                        Text(
                          _storage.value.limits.quotaBytes == 0
                              ? 'Зарезервировано ${_size(_server!.reservedBytes)}. Квота не задана.'
                              : 'Зарезервировано ${_size(_server!.reservedBytes)} из ${_size(_storage.value.limits.quotaBytes)}',
                        ),
                        Text(
                          _server!.acceptingNew
                              ? 'Новые задания разрешены'
                              : 'Новые задания на паузе · текущие продолжаются',
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton(
                            onPressed: _busy ? null : _toggleNewJobs,
                            child: Text(
                              _server!.acceptingNew
                                  ? 'Приостановить новые задания'
                                  : 'Разрешить новые задания',
                            ),
                          ),
                        ),
                      ] else
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton(
                            onPressed: _busy ? null : _loadStorage,
                            child: const Text('Открыть хранилище'),
                          ),
                        ),
                      const SizedBox(height: 18),
                    ],
                    if (_section == 1) ...[
                      Text('Задания', style: theme.textTheme.headlineSmall),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _busy ? null : _history,
                          icon: const Icon(Icons.history),
                          label: const Text('История'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (jobs.isEmpty) const Text('Пока нет заданий'),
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
                              for (final job in jobs)
                                SizedBox(
                                  width: width,
                                  child: _JobRow(
                                    job,
                                    thumbnails: _thumbnails,
                                    onPreview: _busy
                                        ? null
                                        : () => _previewJob(job),
                                    onCancel: _busy
                                        ? null
                                        : () => _cancelJob(job),
                                    onClear: _busy || job['returning'] == true
                                        ? null
                                        : () => _clearResult(job),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

@visibleForTesting
Future<bool?> confirmCompanionExit(BuildContext context) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    scrollable: true,
    title: const Text('Закрыть спутник?'),
    content: const Text(
      'Приём выключится. Обработка и передача могут прерваться. '
      'Принятые файлы и готовые копии останутся на ПК. '
      'Чтобы продолжить, запустите спутник и включите приём.',
    ),
    actions: [
      TextButton(
        autofocus: true,
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Оставить открытым'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Закрыть спутник'),
      ),
    ],
  ),
);

class _JobRow extends StatelessWidget {
  const _JobRow(
    this.job, {
    this.onClear,
    this.onCancel,
    this.onPreview,
    this.thumbnails,
  });
  final Json job;
  final VoidCallback? onClear;
  final VoidCallback? onCancel;
  final VoidCallback? onPreview;
  final SelectionThumbnails? thumbnails;

  @override
  Widget build(BuildContext context) {
    final cleared = job['resultCleared'] == true;
    final retained = job['retainedBytes'] as int? ?? 0;
    final state = switch (job['state']) {
      'awaiting_input' => 'Ожидает файл',
      'receiving' => 'Принимаем файл',
      'queued' => 'В очереди',
      'encoding' => 'Сжимаем',
      'storage_wait' => switch (job['error']) {
        'no_space' => 'На ПК мало места · вход сохранён',
        'resource_limit' => 'Не хватило ресурсов кодера · вход сохранён',
        'worker_stalled' => 'Нет прогресса кодирования · нужна сверка',
        _ => 'Хранилище ПК недоступно · нужна сверка',
      },
      'ready' when cleared => 'Возврат с ПК прекращён',
      'ready' when job['returning'] == true => 'Передаём копию на телефон',
      'ready' => 'Готово на ПК · ждём сохранения на телефоне',
      'delivered' when cleared && retained == 0 =>
        'Сохранено на телефоне · копия ПК очищена',
      'delivered' => 'Сохранено на телефоне',
      'cancelled' => 'Отменено',
      'failed' => switch (job['error']) {
        'input_missing' => 'Входной файл недоступен',
        'no_space' => 'На компьютере мало места',
        'result_mismatch' => 'Результат не прошёл проверку',
        _ => 'Не удалось обработать файл',
      },
      _ => 'Требуется проверка',
    };
    final video = job['mime'] == 'video/mp4';
    final result = job['resultBytes'] as int?;
    final input = _size(job['bytes'] as int);
    final cancellable = CompanionServer.canCancelJob(job);
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (thumbnails != null &&
              job['sha256'] is String &&
              !const ['awaiting_input', 'receiving'].contains(job['state']))
            Padding(
              padding: const EdgeInsets.all(16),
              child: GestureDetector(
                onLongPress: onPreview,
                child: SelectionThumbnailView(
                  large: true,
                  original: false,
                  store: thumbnails!,
                  id: job['id'] as String,
                  digest: job['sha256'] as String,
                  mime: job['mime'] as String?,
                  name: job['displayName'] is String
                      ? job['displayName'] as String
                      : 'Файл ${(job['id'] as String).substring(0, 8)}',
                ),
              ),
            ),
          ListTile(
            title: Text(
              input,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(video ? 'Видео · MP4' : 'Фото · JPEG'),
                Text(
                  job['sourceModified'] is int
                      ? _modified(job['sourceModified'] as int)
                      : 'Дата неизвестна',
                ),
                Text(
                  job['displayName'] is String &&
                          (job['displayName'] as String).isNotEmpty
                      ? job['displayName'] as String
                      : 'Файл ${(job['id'] as String).substring(0, 8)}',
                ),
                const SizedBox(height: 8),
                Text(state),
                if (result != null) Text('Копия: ${_size(result)}'),
              ],
            ),
          ),
          if (!const ['awaiting_input', 'receiving'].contains(job['state']))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextButton.icon(
                onPressed: onPreview,
                icon: const Icon(Icons.open_in_new),
                label: const Text('Просмотр файла'),
              ),
            ),
          if (companionRecoveryHint(
                job['state'] as String?,
                job['error'] as String?,
              )
              case final hint?)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(hint),
            ),
          if (cancellable ||
              (retained > 0 &&
                  (job['state'] == 'ready' || job['state'] == 'delivered')))
            Padding(
              padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  if (cancellable)
                    TextButton(
                      onPressed: onCancel,
                      child: const Text('Отменить на ПК'),
                    ),
                  if (retained > 0 &&
                      (job['state'] == 'ready' || job['state'] == 'delivered'))
                    TextButton(
                      onPressed: onClear,
                      child: Text(
                        cleared ? 'Повторить очистку' : 'Очистить копию на ПК',
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
