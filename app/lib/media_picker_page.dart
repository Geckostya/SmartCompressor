import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'media_catalog.dart';
import 'media_viewer.dart';

class MediaPickerResult {
  const MediaPickerResult(
    this.entries, {
    this.systemPicker = false,
    this.resolved = const [],
  });
  final List<MediaEntry> entries;
  final bool systemPicker;
  final List<Map<String, Object?>> resolved;
}

class MediaPickerPage extends StatefulWidget {
  const MediaPickerPage({
    super.key,
    this.catalog,
    this.history = const {},
    this.initialShowCompressed = false,
    this.onShowCompressedChanged,
  });
  final MediaCatalog? catalog;
  final Map<String, CatalogHistory> history;
  final bool initialShowCompressed;
  final Future<bool> Function(bool)? onShowCompressedChanged;
  @override
  State<MediaPickerPage> createState() => _MediaPickerPageState();
}

class _MediaPickerPageState extends State<MediaPickerPage>
    with WidgetsBindingObserver {
  late final MediaCatalog _catalog = widget.catalog ?? const MediaCatalog();
  final Map<String, MediaEntry> _selected = {};
  final _thumbnails = _ThumbnailPool();
  final Set<String> _unrefreshed = {};
  final Map<String, CatalogHistory> _verifiedHistory = {};
  final Set<String> _historyChecked = {};
  late bool _showCompressed = widget.initialShowCompressed;
  bool _savingFilter = false;
  bool _checkingHistory = false;
  bool _previewing = false;
  List<MediaEntry> _items = [];
  CatalogAccess? _access;
  MediaKind _kind = MediaKind.all;
  MediaSort _sort = MediaSort.largest;
  bool _resolving = false;
  int _resolveVersion = 0;
  bool _busy = false, _more = false, _onlySelected = false, _leaving = false;
  String? _error;
  int _generation = 0;
  int _nextOffset = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    _cancelHistory();
    _thumbnails.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _cancelHistory() async {
    try {
      await _catalog.cancelHistoryChecks();
    } catch (_) {
      /* Optional native cancellation. */
    }
  }

  Future<void> _checkHistory(
    int generation,
    List<MediaEntry> candidates,
  ) async {
    if (widget.history.isEmpty) return;
    if (mounted) setState(() => _checkingHistory = true);
    final checked = <String>{};
    final verified = <String, CatalogHistory>{};
    for (final entry in candidates) {
      if (!mounted || generation != _generation) return;
      if (_historyChecked.contains(entry.uri)) continue;
      final history = historyForMedia(entry, widget.history);
      if (history == null || history.digest == null) continue;
      bool matches = false;
      try {
        matches = await _catalog.matchesHistory(entry, history);
      } catch (_) {
        /* Unknown files stay visible. */
      }
      if (!mounted || generation != _generation) return;
      checked.add(entry.uri);
      if (matches) {
        verified[entry.uri] = history;
      }
    }
    if (mounted && generation == _generation) {
      setState(() {
        _historyChecked.addAll(checked);
        for (final uri in checked) {
          _verifiedHistory.remove(uri);
        }
        _verifiedHistory.addAll(verified);
        _checkingHistory = false;
      });
    }
  }

  Future<void> _setShowCompressed(bool value) async {
    if (_savingFilter) return;
    setState(() => _savingFilter = true);
    final saved =
        await (widget.onShowCompressedChanged?.call(value) ??
            Future.value(true));
    if (!mounted) return;
    setState(() {
      _savingFilter = false;
      if (saved) _showCompressed = value;
    });
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось сохранить фильтр. Повторите.'),
        ),
      );
    }
  }

  Future<void> _preview(MediaEntry entry) async {
    if (_previewing || _resolving || _leaving) return;
    setState(() => _previewing = true);
    try {
      await showMediaViewer(
        context,
        title: entry.name,
        sources: [
          ViewerSource(
            uri: entry.uri,
            label: entry.mime == 'video/mp4' ? 'Видео' : 'Фото',
            mime: entry.mime,
            external: () => _catalog.preview(entry),
          ),
        ],
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Просмотр не открылся. Выбор сохранён. Проверьте доступ и приложение для фото или видео.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh({bool request = false, bool more = false}) async {
    if (more && _busy) return;
    final generation = ++_generation;
    // MethodChannel preserves FIFO delivery: cancellation is queued before
    // the new page's native checks, without delaying its metadata/controls.
    unawaited(_cancelHistory());
    setState(() {
      _busy = true;
      _error = null;
      _checkingHistory = false;
      if (!more) {
        _verifiedHistory.clear();
        _historyChecked.clear();
      }
    });
    try {
      final access = await (request
          ? _catalog.requestAccess()
          : _catalog.access());
      final page = access.any
          ? await _catalog.page(
              kind: _kind,
              sort: _sort,
              offset: more ? _nextOffset : 0,
            )
          : null;
      if (!mounted || generation != _generation) return;
      // Publish ordinary rows immediately. A historical candidate remains
      // visible/selectable as metadata, with a neutral preview until verified;
      // it is never assumed compressed or flashed as a photo then hidden.
      setState(() {
        _access = access;
        if (!more) _unrefreshed.addAll(_selected.keys);
        for (final entry in page?.items ?? <MediaEntry>[]) {
          if (_selected.containsKey(entry.uri)) {
            _selected[entry.uri] = entry;
            _unrefreshed.remove(entry.uri);
          }
        }
        final known = more ? _items.map((e) => e.uri).toSet() : <String>{};
        final previousCount = more ? _items.length : 0;
        _items = [
          ...(more ? _items : <MediaEntry>[]),
          ...?page?.items.where(
            (e) =>
                const ['image/jpeg', 'video/mp4'].contains(e.mime) &&
                known.add(e.uri),
          ),
        ];
        _nextOffset = (more ? _nextOffset : 0) + (page?.items.length ?? 0);
        _more = (page?.hasMore ?? false) && (page?.items.isNotEmpty ?? false);
        if (more &&
            _items.length == previousCount &&
            (page?.hasMore ?? false)) {
          _more = false;
          _error = 'Список изменился или устройство не поддерживает продолжение. Обновите список или выберите через Android.';
        }
      });
      unawaited(_checkHistory(generation, _items.toList()));
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(
          () => _error =
              'Не удалось загрузить файлы. Выбор сохранён. Попробуйте ещё раз.',
        );
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  void _toggle(MediaEntry entry) {
    if (_resolving || _leaving) return;
    setState(() {
      if (_selected.containsKey(entry.uri)) {
        _selected.remove(entry.uri);
      } else {
        _selected[entry.uri] = entry;
      }
    });
  }

  Future<void> _finish(MediaPickerResult? result) async {
    if (_resolving || _leaving) return;
    if (result != null && result.entries.isNotEmpty) {
      final version = ++_resolveVersion;
      setState(() => _resolving = true);
      try {
        final rows = await _catalog.resolve(
          result.entries.map((e) => e.uri).toList(),
          cancelled: () => !mounted || version != _resolveVersion,
        );
        final names = {
          for (final entry in result.entries) entry.uri: entry.name,
        };
        result = MediaPickerResult(
          result.entries,
          resolved: [
            for (final row in rows)
              {...row, 'name': names[row['uri']] ?? row['name']},
          ],
        );
      } catch (_) {
        if (!mounted || version != _resolveVersion) return;
        if (mounted) {
          setState(() {
            _resolving = false;
            _onlySelected = true;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Не все файлы доступны. Выбор сохранён: исключите недоступные файлы или обновите доступ.',
              ),
            ),
          );
        }
        return;
      }
      if (!mounted || version != _resolveVersion) return;
    }
    setState(() => _leaving = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.pop(context, result);
  }

  Future<void> _leave({bool system = false}) async {
    if (_resolving) {
      _cancelResolve();
      return;
    }
    if (_leaving) return;
    if (_selected.isNotEmpty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Сбросить выбор?'),
          content: Text(
            system ? 'Текущий выбор не переносится в системную галерею.' : 'Выбранные файлы не будут добавлены. Оригиналы останутся на месте.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Остаться'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Сбросить выбор'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    await _finish(
      system ? const MediaPickerResult([], systemPicker: true) : null,
    );
  }

  void _cancelResolve() {
    _resolveVersion++;
    setState(() => _resolving = false);
  }

  String _size(int? bytes) => bytes == null
      ? 'Размер неизвестен'
      : bytes >= 1073741824
      ? '${(bytes / 1073741824).toStringAsFixed(2)} ГиБ'
      : '${(bytes / 1048576).toStringAsFixed(1)} МиБ';

  String _date(int? seconds) {
    if (seconds == null || seconds <= 0 || seconds > 253402300799) {
      return 'Дата неизвестна';
    }
    final value = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    return '${value.day.toString().padLeft(2, '0')}.${value.month.toString().padLeft(2, '0')}.${value.year}';
  }

  @override
  Widget build(BuildContext context) {
    final entries = _onlySelected
        ? _selected.values.toList()
        : _items
              .where(
                (entry) =>
                    _showCompressed ||
                    !_verifiedHistory.containsKey(entry.uri) ||
                    _selected.containsKey(entry.uri),
              )
              .toList();
    final total = _selected.values.fold<int>(0, (n, e) => n + (e.bytes ?? 0));
    final unknown = _selected.values.any((e) => e.bytes == null);
    return PopScope(
      canPop: (!_resolving && _selected.isEmpty) || _leaving,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Файлы', maxLines: 1),
          actions: [
            IconButton(
              tooltip: 'Обновить список',
              icon: const Icon(Icons.refresh),
              onPressed: _busy ? null : _refresh,
            ),
            IconButton(
              tooltip: 'О выборе файлов',
              icon: const Icon(Icons.info_outline),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('О выборе файлов'),
                  scrollable: true,
                  content: const Text(
                    'Телефон проверит контейнер, кодеки и дорожки каждого файла. Копия видео сохраняется в MP4. Если нужно преобразовать цвет, изменение появится в параметрах запуска. Скрываем только файлы, чьи байты совпали с успешной историей.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Понятно'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          leading: BackButton(onPressed: _leave),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.all(16),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('JPEG и видео'),
                            TextButton.icon(
                              onPressed: () => _leave(system: true),
                              icon: const Icon(Icons.photo_library_outlined),
                              label: const Text('Выбрать через Android'),
                            ),
                            if (_access?.any != true && _selected.isNotEmpty)
                              FilterChip(
                                label: Text('Выбранные (${_selected.length})'),
                                selected: _onlySelected,
                                onSelected: (value) =>
                                    setState(() => _onlySelected = value),
                              ),
                            if (_access?.limited == true) ...[
                              const Text(
                                'Показаны только доступные файлы. Выбор можно расширить в системном окне.',
                              ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _refresh(request: true),
                                child: const Text('Изменить доступ'),
                              ),
                            ],
                            if (_access?.any == true) ...[
                              SwitchListTile.adaptive(
                                key: const Key('show-compressed'),
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Показывать сжатые'),
                                value: _showCompressed,
                                onChanged: _savingFilter
                                    ? null
                                    : _setShowCompressed,
                              ),
                              if (_checkingHistory)
                                const Text('Проверяем совпадения с историей…'),
                              if (!_showCompressed &&
                                  _verifiedHistory.isNotEmpty)
                                Text(
                                  'Скрыто по подтверждённой истории: ${_verifiedHistory.keys.where((uri) => !_selected.containsKey(uri)).length}',
                                ),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  for (final item in [
                                    (MediaKind.all, 'Все'),
                                    (MediaKind.image, 'Фото'),
                                    (MediaKind.video, 'Видео'),
                                  ])
                                    ChoiceChip(
                                      label: Text(item.$2),
                                      selected: _kind == item.$1,
                                      onSelected: _busy
                                          ? null
                                          : (_) {
                                              setState(() => _kind = item.$1);
                                              _refresh();
                                            },
                                    ),
                                  if (_selected.isNotEmpty || _onlySelected)
                                    FilterChip(
                                      label: Text(
                                        'Выбранные (${_selected.length})',
                                      ),
                                      selected: _onlySelected,
                                      onSelected: (v) =>
                                          setState(() => _onlySelected = v),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              DropdownButtonFormField<MediaSort>(
                                initialValue: _sort,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Сортировка',
                                  border: OutlineInputBorder(),
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: MediaSort.largest,
                                    child: Text('Сначала крупные'),
                                  ),
                                  DropdownMenuItem(
                                    value: MediaSort.newest,
                                    child: Text('Сначала новые'),
                                  ),
                                ],
                                onChanged: _busy
                                    ? null
                                    : (value) {
                                        if (value != null) {
                                          setState(() => _sort = value);
                                          _refresh();
                                        }
                                      },
                              ),
                            ],
                            if (_error != null) ...[
                              const SizedBox(height: 12),
                              Text(_error!),
                              TextButton(
                                onPressed: _busy ? null : _refresh,
                                child: const Text('Повторить'),
                              ),
                            ],
                            if (!_busy && _access?.any == false) ...[
                              const SizedBox(height: 24),
                              Text(
                                'Ваша галерея, ваш выбор',
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Разрешите доступ, чтобы видеть размеры и выбирать самые большие файлы. Можно выбрать файлы через Android без доступа ко всей галерее.',
                              ),
                              const SizedBox(height: 16),
                              FilledButton(
                                onPressed: () => _refresh(request: true),
                                child: const Text('Открыть галерею'),
                              ),
                            ],
                            if (!_busy &&
                                _access?.any == true &&
                                entries.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 24,
                                ),
                                child: Text(
                                  _onlySelected ? 'Пока ничего не выбрано' : 'Здесь пока нет доступных файлов. Попробуйте другой фильтр или выбор через Android.',
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    SliverLayoutBuilder(
                      builder: (context, constraints) {
                        final large =
                            MediaQuery.textScalerOf(context).scale(14) > 20;
                        final columns =
                            ((constraints.crossAxisExtent - 30) /
                                    (large ? 300 : 156))
                                .floor()
                                .clamp(1, 4);
                        return SliverList.builder(
                          itemCount: (entries.length / columns).ceil(),
                          itemBuilder: (context, row) => Padding(
                            padding: const EdgeInsets.fromLTRB(15, 0, 15, 12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var col = 0; col < columns; col++) ...[
                                  if (col > 0) const SizedBox(width: 12),
                                  Expanded(
                                    child: row * columns + col < entries.length
                                        ? _mediaCard(
                                            entries[row * columns + col],
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    if (_busy)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      ),
                    if (!_busy && _more && !_onlySelected)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: OutlinedButton(
                            onPressed: () => _refresh(more: true),
                            child: const Text('Показать ещё'),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .35,
                ),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 16,
                      runSpacing: 8,
                      children: [
                        Text(
                          'Выбрано: ${_selected.length} · ${_size(total)}${unknown ? ' + неизвестный размер' : ''}',
                        ),
                        if (_resolving)
                          TextButton(
                            onPressed: _cancelResolve,
                            child: const Text('Отменить проверку доступа'),
                          ),
                        FilledButton(
                          onPressed: _selected.isEmpty || _resolving || _leaving
                              ? null
                              : () => _finish(
                                  MediaPickerResult(_selected.values.toList()),
                                ),
                          child: Text(
                            _resolving ? 'Проверяем доступ…' : 'Продолжить',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mediaCard(MediaEntry entry) {
    final chosen = _selected.containsKey(entry.uri);
    final history =
        _verifiedHistory[entry.uri] ?? historyForMedia(entry, widget.history);
    final verified = _verifiedHistory.containsKey(entry.uri);
    final pendingHistory =
        !_showCompressed &&
        !chosen &&
        history?.digest != null &&
        !_historyChecked.contains(entry.uri);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: chosen
          ? Theme.of(context).colorScheme.surfaceContainerHighest
          : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: chosen
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.outlineVariant,
          width: chosen ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            excludeFromSemantics: true,
            canRequestFocus: false,
            onTap: _resolving || _leaving ? null : () => _toggle(entry),
            onLongPress: _resolving || _leaving ? null : () => _preview(entry),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeSemantics(
                        child: pendingHistory
                            ? const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Text('Проверяем историю'),
                                ),
                              )
                            : _Thumbnail(
                                key: ValueKey('$_generation:${entry.uri}'),
                                pool: _thumbnails,
                                catalog: _catalog,
                                entry: entry,
                              ),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: Material(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.circular(8),
                          child: Checkbox(
                            value: chosen,
                            semanticLabel: 'Выбрать ${entry.name}',
                            onChanged: _resolving || _leaving
                                ? null
                                : (_) => _toggle(entry),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _size(entry.bytes),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(entry.mime == 'video/mp4' ? 'Видео' : 'Фото · JPEG'),
                      Text(
                        _date(entry.modified),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        entry.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_unrefreshed.contains(entry.uri))
                        const Text(
                          'Данные из прошлого выбора. Доступ проверим перед продолжением.',
                        ),
                      if (verified)
                        Text(
                          history!.label == 'Записан как результат'
                              ? 'Ранее созданная копия'
                              : 'Исходник уже сжимали',
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _previewing || _resolving || _leaving
                  ? null
                  : () => _preview(entry),
              icon: const Icon(Icons.open_in_new),
              label: Text('Просмотр', semanticsLabel: 'Просмотр ${entry.name}'),
            ),
          ),
          if (history != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.history),
                label: Text(
                  'Об истории файла',
                  semanticsLabel: 'Об истории файла ${entry.name}',
                ),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    scrollable: true,
                    title: Text(history.label),
                    content: Text(
                      '${entry.name}\n\n${verified ? 'Содержимое совпало с успешной историей SHA-256. Прежняя копия сейчас не проверялась.' : history.detail}',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Понятно'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({
    super.key,
    required this.catalog,
    required this.entry,
    required this.pool,
  });
  final MediaCatalog catalog;
  final MediaEntry entry;
  final _ThumbnailPool pool;
  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late final _ThumbnailRequest _request = widget.pool.add(
    widget.catalog,
    widget.entry,
  );
  @override
  void dispose() {
    widget.pool.cancel(_request);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: FutureBuilder<Uint8List?>(
      future: _request.result.future,
      builder: (context, snapshot) {
        final fallback = ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Icon(
            widget.entry.mime.startsWith('video/')
                ? Icons.movie_outlined
                : Icons.image_outlined,
          ),
        );
        return snapshot.data == null
            ? fallback
            : Image.memory(
                snapshot.data!,
                fit: BoxFit.cover,
                cacheWidth: 384,
                frameBuilder: (context, child, frame, synchronous) =>
                    frame == null ? fallback : child,
                errorBuilder: (_, _, _) => fallback,
              );
      },
    ),
  );
}

// Only mounted lazy-list rows enqueue work. Disposed rows leave the queue;
// two active calls leave capacity for a native catalog query.
class _ThumbnailRequest {
  _ThumbnailRequest(this.catalog, this.entry);
  final MediaCatalog catalog;
  final MediaEntry entry;
  Future<Uint8List?> load() => catalog.thumbnail(entry.uri);
  final result = Completer<Uint8List?>();
  bool cancelled = false;
}

class _ThumbnailPool {
  // Entry identity scopes reuse to one metadata snapshot. A native refresh
  // produces fresh entries, so a same-size edit cannot inherit a stale image.
  final _cache = <(MediaCatalog, MediaEntry), Uint8List>{};
  int _cacheBytes = 0;
  bool _disposed = false;
  final List<_ThumbnailRequest> _queue = [];
  int _active = 0;
  _ThumbnailRequest add(MediaCatalog catalog, MediaEntry entry) {
    final request = _ThumbnailRequest(catalog, entry);
    final key = (catalog, entry);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      request.result.complete(cached);
      return request;
    }
    _queue.add(request);
    _drain();
    return request;
  }

  void cancel(_ThumbnailRequest request) {
    request.cancelled = true;
    _queue.remove(request);
    if (!request.result.isCompleted) request.result.complete(null);
  }

  void _drain() {
    if (_disposed) return;
    while (_active < 2 && _queue.isNotEmpty) {
      final request = _queue.removeAt(0);
      _active++;
      _run(request);
    }
  }

  Future<void> _run(_ThumbnailRequest request) async {
    Uint8List? bytes;
    for (var attempt = 0; attempt < 3 && !request.cancelled; attempt++) {
      try {
        bytes = await request.load();
        break;
      } catch (_) {
        if (attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 150 * (attempt + 1)),
          );
        }
      }
    }
    if (!request.result.isCompleted) {
      request.result.complete(request.cancelled ? null : bytes);
    }
    if (bytes != null && !request.cancelled && !_disposed) {
      final key = (request.catalog, request.entry);
      _cacheBytes -= _cache.remove(key)?.length ?? 0;
      _cache[key] = bytes;
      _cacheBytes += bytes.length;
      while (_cache.length > 32 || _cacheBytes > 3 * 1024 * 1024) {
        final evicted = _cache.remove(_cache.keys.first)!;
        _cacheBytes -= evicted.length;
        unawaited(ResizeImage(MemoryImage(evicted), width: 384).evict());
      }
    }
    _active--;
    _drain();
  }

  void dispose() {
    _disposed = true;
    for (final request in _queue.toList()) {
      cancel(request);
    }
    for (final bytes in _cache.values) {
      unawaited(ResizeImage(MemoryImage(bytes), width: 384).evict());
    }
    _cache.clear();
    _cacheBytes = 0;
  }
}
