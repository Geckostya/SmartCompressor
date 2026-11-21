import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'selection_thumbnails.dart';

class SelectionThumbnailView extends StatefulWidget {
  const SelectionThumbnailView({
    super.key,
    required this.store,
    required this.id,
    required this.name,
    required this.mime,
    required this.digest,
    this.regenerate,
    this.large = false,
    this.original = true,
    this.uri,
    this.revision = '',
  });
  final SelectionThumbnails store;
  final String id;
  final String name;
  final String? mime;
  final String? digest;
  final Future<Uint8List?> Function()? regenerate;
  final bool large;
  final bool original;
  final String? uri;
  final String revision;

  @override
  State<SelectionThumbnailView> createState() => _SelectionThumbnailViewState();
}

class _SelectionThumbnailViewState extends State<SelectionThumbnailView> {
  Future<Uint8List?>? _future;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(SelectionThumbnailView old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id ||
        old.digest != widget.digest ||
        old.uri != widget.uri ||
        old.revision != widget.revision ||
        old.store != widget.store) {
      _read();
    }
  }

  void _read() {
    _future = _load();
  }

  Future<Uint8List?> _load() async {
    if (widget.digest != null) {
      final bytes = await widget.store.load(widget.id, widget.digest!);
      if (bytes != null) return bytes;
    }
    return widget.uri == null
        ? null
        : widget.store.loadUri(widget.id, widget.uri!, widget.revision);
  }

  Future<void> _retry() async {
    final regenerate = widget.regenerate;
    final digest = widget.digest;
    if (_refreshing || regenerate == null || digest == null) return;
    setState(() {
      _refreshing = true;
      _future = widget.store.refresh(widget.id, digest, regenerate);
    });
    try {
      await _future;
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  IconData get _type => widget.mime?.startsWith('video/') == true
      ? Icons.movie_outlined
      : widget.mime?.startsWith('image/') == true
      ? Icons.image_outlined
      : Icons.insert_drive_file_outlined;

  Widget _missing() => widget.regenerate != null && !_refreshing
      ? IconButton(
          onPressed: _retry,
          icon: const Icon(Icons.refresh),
          tooltip: 'Миниатюра недоступна. Повторить для ${widget.name}',
        )
      : Tooltip(
          message: 'Миниатюра недоступна: ${widget.name}',
          child: Center(child: Icon(_type)),
        );

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widget.large ? double.infinity : 64,
    height: widget.large ? 192 : 64,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: _future == null
            ? Tooltip(
                message: 'Нет миниатюры: ${widget.name}',
                child: Center(child: Icon(_type)),
              )
            : FutureBuilder<Uint8List?>(
                future: _future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return Semantics(
                      label: 'Загружаем миниатюру ${widget.name}',
                      child: const Center(
                        child: SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    );
                  }
                  final bytes = snapshot.data;
                  if (bytes == null) return _missing();
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Image(
                        semanticLabel:
                            'Миниатюра ${widget.original ? 'исходника' : 'файла'} ${widget.name}',
                        image: selectionThumbnailImage(bytes),
                        fit: BoxFit.cover,
                        frameBuilder: (context, child, frame, synchronous) =>
                            frame == null
                            ? const Center(
                                child: SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : child,
                        errorBuilder: (context, error, stack) => _missing(),
                      ),
                      if (widget.mime == 'video/mp4')
                        Positioned(
                          right: 4,
                          bottom: 4,
                          child: ExcludeSemantics(
                            child: Container(
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.surface,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Icon(
                                Icons.videocam,
                                size: 16,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
      ),
    ),
  );
}
