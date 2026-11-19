import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'companion_limits.dart';
import 'companion_storage.dart';

class CompanionStoragePage extends StatefulWidget {
  const CompanionStoragePage({super.key, required this.storage});
  final CompanionStorage storage;
  @override
  State<CompanionStoragePage> createState() => _CompanionStoragePageState();
}

class _CompanionStoragePageState extends State<CompanionStoragePage> {
  static const _platform = MethodChannel('smartcompressor/companion');
  final _form = GlobalKey<FormState>();
  late int _quota, _reserve, _days;
  late bool _awake;
  bool _platformBusy = false;
  bool? _startup;
  bool _startupConflict = false;
  String? _message;
  CompanionStorage get storage => widget.storage;
  @override
  void initState() {
    super.initState();
    _quota = storage.value.limits.quotaBytes ~/ mebibyte;
    _reserve = storage.value.limits.reserveBytes ~/ mebibyte;
    _awake = storage.value.keepAwake;
    _days = storage.value.deliveredDays;
    unawaited(_readStartup());
    unawaited(storage.refreshSpace());
  }

  Future<void> _readStartup() async {
    try {
      final value = await _platform.invokeMapMethod<String, Object?>(
        'getStartup',
      );
      if (mounted) {
        setState(() {
          _startup = value?['enabled'] == true;
          _startupConflict = value?['conflict'] == true;
        });
      }
    } on PlatformException {
      if (mounted) {
        setState(
          () => _message = 'Не удалось прочитать настройку запуска Windows.',
        );
      }
    } on MissingPluginException {
      if (mounted) {
        setState(
          () => _message = 'Запуск при входе доступен в Windows-сборке.',
        );
      }
    }
  }

  Future<void> _startupChanged(bool value) async {
    setState(() => _platformBusy = true);
    try {
      final result = await _platform.invokeMapMethod<String, Object?>(
        'setStartup',
        value,
      );
      if (mounted) setState(() => _startup = result?['enabled'] == true);
    } on PlatformException {
      if (mounted) {
        setState(
          () => _message = 'Windows не изменил автозапуск. Проверьте права, путь приложения и другие установки SmartCompressor.',
        );
      }
    } finally {
      if (mounted) setState(() => _platformBusy = false);
    }
  }

  Future<void> _select(bool existing) async {
    setState(() => _platformBusy = true);
    try {
      final path = await _platform.invokeMethod<String>('chooseStorageFolder');
      if (path == null || !mounted) return;
      if (existing) {
        await storage.locateExisting(path);
      } else {
        await storage.chooseParent(path);
      }
      await storage.refreshSpace();
    } on PlatformException {
      if (mounted) {
        setState(
          () =>
              _message = 'Системный выбор папки недоступен. Повторите попытку.',
        );
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _message = 'Выбор папки доступен в Windows-сборке.');
      }
    } finally {
      if (mounted) setState(() => _platformBusy = false);
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    await storage.saveOptions(
      limits: CompanionLimits(
        quotaBytes: _quota * mebibyte,
        reserveBytes: _reserve * mebibyte,
      ),
      keepAwake: _awake,
      deliveredDays: _days,
    );
    if (mounted && storage.error == null) {
      setState(
        () => _message = 'Настройки сохранены. Новая квота ограничивает новый вход; принятые задания не удаляются.',
      );
    }
  }

  Future<void> _clear() async {
    final server = storage.server;
    if (server == null) return;
    final ids = server.clearableWorkingJobs;
    if (ids.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Очистить завершённые рабочие файлы?'),
        content: Text(
          'Заданий: ${ids.length}. Удалятся копии ПК с подтверждением доставки и остатки отменённых/ошибочных заданий. Журнал и квитанции останутся. Для повторной обработки после очистки понадобится исходник. Недоставленные готовые копии сохраняются.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Оставить файлы'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Очистить рабочие файлы'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await server.clearWorkingFiles(ids);
      if (mounted) {
        setState(() => _message = 'Завершённые рабочие файлы очищены.');
      }
    } on StateError catch (e) {
      if (mounted) setState(() => _message = e.message);
    } on FileSystemException {
      if (!mounted) return;
      setState(
        () =>
            _message = 'Очистка не завершилась. Проверьте доступ и повторите.',
      );
    }
    await storage.refreshSpace();
  }

  String _space(int bytes) => '${(bytes / mebibyte).toStringAsFixed(1)} МиБ';

  Widget _section(String title, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 16),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: storage,
    builder: (context, _) {
      final enabled = storage.canConfigure && !_platformBusy;
      final configured = storage.value.storeId != null;
      final server = storage.server;
      return Scaffold(
        appBar: AppBar(title: const Text('Хранилище и работа ПК')),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1192),
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: constraints.maxWidth < 750 ? 15 : 32,
                    vertical: 12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _section('Рабочая папка', [
                        SelectableText(storage.value.root),
                        if (storage.error != null)
                          Semantics(
                            liveRegion: true,
                            child: Text(storage.error!),
                          ),
                        if (storage.notice != null)
                          Semantics(
                            liveRegion: true,
                            child: Text(storage.notice!),
                          ),
                        Text(
                          storage.freeBytes == null
                              ? 'Свободное место: неизвестно'
                              : 'Свободно: ${_space(storage.freeBytes!)}',
                        ),
                        if (server != null)
                          Text(
                            storage.value.limits.quotaBytes == 0
                                ? 'Зарезервировано: ${_space(server.reservedBytes)}. Квота не задана.'
                                : 'Зарезервировано: ${_space(server.reservedBytes)} из ${_space(storage.value.limits.quotaBytes)}',
                          ),
                        const SizedBox(height: 8),
                        if (!storage.canConfigure &&
                            !storage.busy &&
                            storage.error != null)
                          TextButton(
                            onPressed: storage.retryInitialization,
                            child: const Text('Повторить чтение настроек'),
                          ),
                        if (storage.needsSetup)
                          const Text(
                            'Выберите место до включения приёма. В выбранном каталоге будет создана папка SmartCompressor.',
                          ),
                        if (configured)
                          const ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text('Как перенести рабочую папку'),
                            children: [
                              Text(
                                'Выключите приём, доставьте или отмените незавершённые задания и очистите рабочие файлы. Журнал и сопряжение переносятся с проверкой.',
                              ),
                            ],
                          ),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            if (storage.needsSetup)
                              FilledButton(
                                onPressed: enabled
                                    ? () async {
                                        await storage.useDefault();
                                        await storage.refreshSpace();
                                      }
                                    : null,
                                child: const Text('Использовать эту папку'),
                              ),
                            OutlinedButton(
                              onPressed: enabled ? () => _select(false) : null,
                              child: Text(
                                configured
                                    ? 'Перенести в другую папку'
                                    : 'Выбрать папку',
                              ),
                            ),
                            if (configured)
                              TextButton(
                                onPressed: enabled ? () => _select(true) : null,
                                child: const Text('Указать прежнюю папку'),
                              ),
                            TextButton(
                              onPressed: enabled ? storage.refreshSpace : null,
                              child: const Text('Обновить место'),
                            ),
                            if (configured && server?.storageLoaded != true)
                              TextButton(
                                onPressed: enabled ? storage.reopen : null,
                                child: const Text('Повторить открытие'),
                              ),
                          ],
                        ),
                      ]),
                      _section('Хранение и обработка', [
                        Form(
                          key: _form,
                          child: Column(
                            children: [
                              TextFormField(
                                initialValue: '$_quota',
                                enabled: enabled && configured,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Предел хранения, МиБ',
                                  helperText: '0 — по свободному месту',
                                ),
                                validator: (s) {
                                  final n = int.tryParse(s ?? '');
                                  if (n == null || n < 0 || n > 8796093022207) {
                                    return 'Введите неотрицательное число МиБ';
                                  }
                                  return null;
                                },
                                onChanged: (s) => _quota = int.tryParse(s) ?? 0,
                              ),
                              const SizedBox(height: 8),
                              TextFormField(
                                initialValue: '$_reserve',
                                enabled: enabled && configured,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Резерв свободного места, МиБ',
                                ),
                                validator: (s) {
                                  final n = int.tryParse(s ?? '');
                                  if (n == null || n < 0 || n > 8796093022207) {
                                    return 'Введите неотрицательное число МиБ';
                                  }
                                  return null;
                                },
                                onChanged: (s) =>
                                    _reserve = int.tryParse(s) ?? 0,
                              ),
                              const SizedBox(height: 8),
                              DropdownButtonFormField<int>(
                                initialValue: _days,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Очистка доставленных копий',
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: 0,
                                    child: Text('Только вручную'),
                                  ),
                                  DropdownMenuItem(
                                    value: 1,
                                    child: Text('Через сутки'),
                                  ),
                                  DropdownMenuItem(
                                    value: 7,
                                    child: Text('Через 7 дней'),
                                  ),
                                  DropdownMenuItem(
                                    value: 30,
                                    child: Text('Через 30 дней'),
                                  ),
                                ],
                                onChanged: enabled && configured
                                    ? (value) => setState(() => _days = value!)
                                    : null,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Квота учитывает вход и возможный результат. Её уменьшение не удаляет данные. Недоставленное не очищается по сроку. Старые квитанции без даты остаются до ручной очистки.',
                        ),
                        const Divider(height: 32),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Не давать ПК уснуть во время обработки и передачи',
                          ),
                          subtitle: const Text(
                            'Монитор может гаснуть. Ручной сон, закрытие крышки и отключение питания остаются под управлением Windows.',
                          ),
                          value: _awake,
                          onChanged: enabled && configured
                              ? (v) => setState(() => _awake = v)
                              : null,
                        ),
                        FilledButton(
                          onPressed: enabled && configured ? _save : null,
                          child: const Text('Сохранить настройки'),
                        ),
                      ]),
                      _section('Запуск и выход', [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Открывать спутник при входе в Windows',
                          ),
                          subtitle: Text(
                            _startupConflict
                                ? 'В автозапуске зарегистрирована другая установка. Измените её в настройках Windows.'
                                : 'Приём включается вручную. Для автозапуска оставьте папку приложения на месте.',
                          ),
                          value: _startup ?? false,
                          onChanged:
                              enabled && _startup != null && !_startupConflict
                              ? _startupChanged
                              : null,
                        ),
                        const ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text('Закрытие окна и восстановление'),
                          children: [
                            Text(
                              'Закрытие окна завершает спутник после подтверждения, если он принимает или обрабатывает данные. После сна откройте приложение и выполните сверку на телефоне. Готовые недоставленные копии удерживаются.',
                            ),
                          ],
                        ),
                      ]),
                      _section('Очистка', [
                        Text(
                          'Завершённых заданий с рабочими файлами: ${server?.clearableWorkingJobs.length ?? 0}',
                        ),
                        OutlinedButton(
                          onPressed:
                              enabled &&
                                  (server?.clearableWorkingJobs.isNotEmpty ??
                                      false)
                              ? _clear
                              : null,
                          child: const Text(
                            'Очистить завершённые рабочие файлы',
                          ),
                        ),
                      ]),
                      if (storage.busy || _platformBusy) ...[
                        const SizedBox(height: 12),
                        const LinearProgressIndicator(
                          semanticsLabel: 'Обновляем хранилище',
                        ),
                      ],
                      for (final message in [_message])
                        if (message != null) ...[
                          const SizedBox(height: 12),
                          Semantics(liveRegion: true, child: Text(message)),
                        ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
