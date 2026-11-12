import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'media_catalog.dart';

class MediaPickerResult {
  const MediaPickerResult(this.entries, {this.systemPicker = false});
  final List<MediaEntry> entries;
  final bool systemPicker;
}

class MediaPickerPage extends StatefulWidget {
  const MediaPickerPage({super.key, this.catalog, this.history = const {}});
  final MediaCatalog? catalog;
  final Map<String, CatalogHistory> history;
  @override
  State<MediaPickerPage> createState() => _MediaPickerPageState();
}

class _MediaPickerPageState extends State<MediaPickerPage>
    with WidgetsBindingObserver {
  late final MediaCatalog _catalog = widget.catalog ?? const MediaCatalog();
  final Map<String, MediaEntry> _selected = {};
  final _thumbnails = _ThumbnailPool();
  final Set<String> _unrefreshed = {};
  List<MediaEntry> _items = [];
  CatalogAccess? _access;
  MediaKind _kind = MediaKind.all;
  MediaSort _sort = MediaSort.largest;
  bool _resolving = false;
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
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh({bool request = false, bool more = false}) async {
    if (more && _busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _error = null;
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
          ...?page?.items.where((e) => known.add(e.uri)),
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
    if (!_selected.containsKey(entry.uri) && _selected.length >= 20) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Можно выбрать до 20 файлов за один раз.'),
        ),
      );
      return;
    }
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
      setState(() => _resolving = true);
      try {
        await _catalog.resolve(result.entries.map((e) => e.uri).toList());
      } catch (_) {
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
      if (!mounted) return;
    }
    setState(() => _leaving = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.pop(context, result);
  }

  Future<void> _leave({bool system = false}) async {
    if (_resolving || _leaving) return;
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

  String _size(int? bytes) => bytes == null
      ? 'Размер неизвестен'
      : '${(bytes / 1048576).toStringAsFixed(1)} МБ';
  @override
  Widget build(BuildContext context) {
    final entries = _onlySelected ? _selected.values.toList() : _items;
    final total = _selected.values.fold<int>(0, (n, e) => n + (e.bytes ?? 0));
    final unknown = _selected.values.any((e) => e.bytes == null);
    return PopScope(
      canPop: (!_resolving && _selected.isEmpty) || _leaving,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Выбрать файлы', maxLines: 2),
          actions: [
            IconButton(
              tooltip: 'О выборе файлов',
              icon: const Icon(Icons.info_outline),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('О выборе файлов'),
                  content: const Text(
                    'Можно выбрать до 20 файлов. Оригиналы останутся на месте. Сжатие: JPEG и видео MP4. Совместимость проверим после выбора.',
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
                            const Text('До 20 файлов. Оригиналы сохранятся.'),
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
                                  labelText: 'Порядок',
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
                    SliverList.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final history = historyForMedia(entry, widget.history);
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          child: Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                CheckboxListTile(
                                  value: _selected.containsKey(entry.uri),
                                  onChanged: _resolving || _leaving
                                      ? null
                                      : (_) => _toggle(entry),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  secondary: ExcludeSemantics(
                                    child: _Thumbnail(
                                      key: ValueKey(
                                        '$_generation:${entry.uri}',
                                      ),
                                      pool: _thumbnails,
                                      catalog: _catalog,
                                      entry: entry,
                                    ),
                                  ),
                                  title: Text(entry.name),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${entry.mime.startsWith('video/') ? 'Видео' : 'Фото'} · ${_size(entry.bytes)}',
                                      ),
                                      if (_unrefreshed.contains(entry.uri))
                                        const Text(
                                          'Данные из прошлого выбора. Доступ проверим перед продолжением.',
                                        ),
                                      if (history != null) Text(history.label),
                                    ],
                                  ),
                                ),
                                if (history != null)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        left: 12,
                                        right: 12,
                                        bottom: 4,
                                      ),
                                      child: TextButton.icon(
                                        style: TextButton.styleFrom(
                                          minimumSize: const Size(48, 48),
                                        ),
                                        icon: const Icon(Icons.info_outline),
                                        label: Text(
                                          'Об истории файла',
                                          semanticsLabel:
                                              'Об истории файла ${entry.name}',
                                        ),
                                        onPressed: () => showDialog<void>(
                                          context: context,
                                          builder: (context) => AlertDialog(
                                            title: Text(history.label),
                                            content: SingleChildScrollView(
                                              child: Text(
                                                '${entry.name}\n\n${history.detail}\n\nСвязь по истории, содержимое не сверено.',
                                              ),
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(context),
                                                child: const Text('Понятно'),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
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
                          'Выбрано: ${_selected.length}/20 · ${_size(total)}${unknown ? ' + неизвестный размер' : ''}',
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
    () => widget.catalog.thumbnail(widget.entry.uri),
  );
  @override
  void dispose() {
    widget.pool.cancel(_request);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 56,
    height: 56,
    child: ClipRRect(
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
                  cacheWidth: 112,
                  errorBuilder: (_, _, _) => fallback,
                );
        },
      ),
    ),
  );
}

// Only mounted lazy-list rows enqueue work. Disposed rows leave the queue;
// two active calls leave capacity for a native catalog query.
class _ThumbnailRequest {
  _ThumbnailRequest(this.load);
  final Future<Uint8List?> Function() load;
  final result = Completer<Uint8List?>();
  bool cancelled = false;
}

class _ThumbnailPool {
  final List<_ThumbnailRequest> _queue = [];
  int _active = 0;
  _ThumbnailRequest add(Future<Uint8List?> Function() load) {
    final request = _ThumbnailRequest(load);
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
    _active--;
    _drain();
  }
}
