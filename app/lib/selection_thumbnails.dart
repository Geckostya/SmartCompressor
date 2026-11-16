import 'dart:async';
import 'dart:collection';

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

typedef ThumbnailLoader = Future<Uint8List?> Function(String id, String digest);
typedef ThumbnailKey = ({String id, String digest});

ImageProvider selectionThumbnailImage(Uint8List bytes) => ResizeImage(
  MemoryImage(bytes),
  width: 384,
  height: 384,
  policy: ResizeImagePolicy.fit,
);

class _ThumbnailRequest {
  _ThumbnailRequest(this.key, this.load);
  final ThumbnailKey key;
  final Future<Uint8List?> Function() load;
  final result = Completer<Uint8List?>();
  bool cancelled = false;
}

/// One small platform read at a time. Only owned images are evicted.
class SelectionThumbnails {
  SelectionThumbnails({ThumbnailLoader? load}) : _load = load ?? _native;
  static const maxEntries = 32;
  static const maxPending = 32;
  static const maxBytes = 96 * 1024;
  static const _channel = MethodChannel('smartcompressor/media');
  static final _id = RegExp(r'^[a-f0-9]{32}$');
  static final _digest = RegExp(r'^[a-f0-9]{64}$');

  final ThumbnailLoader _load;
  final _cache = <ThumbnailKey, Uint8List?>{};
  final _timings = <String, Map<Object?, Object?>>{};
  Map<Object?, Object?>? timings(String id) => _timings[id];
  final _pending = <ThumbnailKey, _ThumbnailRequest>{};
  final _queue = Queue<_ThumbnailRequest>();
  bool _active = false;
  bool _disposed = false;

  int get cachedCount => _cache.length;
  int get pendingCount => _pending.length;

  static Future<Uint8List?> _native(String id, String digest) =>
      _channel.invokeMethod<Uint8List>('selectionThumbnail', {
        'id': id,
        'sourceSha256': digest,
      });

  Future<Uint8List?> load(String id, String digest) {
    final key = (id: id, digest: digest);
    if (_disposed || !_id.hasMatch(id) || !_digest.hasMatch(digest)) {
      return Future.value();
    }
    if (_cache.containsKey(key)) {
      final value = _cache.remove(key);
      _cache[key] = value;
      return Future.value(value);
    }
    return _enqueue(key, () => _load(id, digest));
  }

  Future<Uint8List?> loadUri(String id, String uri, String revision) {
    if (_disposed ||
        !_id.hasMatch(id) ||
        Uri.tryParse(uri)?.scheme != 'content') {
      return Future.value();
    }
    // A cosmetic preview key; it is never used as evidence of file identity.
    final key = (id: id, digest: 'preview:$uri:$revision');
    if (_cache.containsKey(key)) return Future.value(_cache[key]);
    return _enqueue(key, () async {
      final result = await _channel.invokeMapMethod<Object?, Object?>(
        'selectionUriThumbnail',
        {'uri': uri},
      );
      if (result?['timings'] case final Map timings) {
        _timings[id] = timings.cast<Object?, Object?>();
        while (_timings.length > maxEntries) {
          _timings.remove(_timings.keys.first);
        }
      }
      return result?['bytes'] as Uint8List?;
    });
  }

  Future<Uint8List?> refresh(
    String id,
    String digest,
    Future<Uint8List?> Function() regenerate,
  ) {
    final key = (id: id, digest: digest);
    if (_disposed || !_id.hasMatch(id) || !_digest.hasMatch(digest)) {
      return Future.value();
    }
    _invalidate(key);
    return _enqueue(key, regenerate, priority: true);
  }

  Future<Uint8List?> _enqueue(
    ThumbnailKey key,
    Future<Uint8List?> Function() load, {
    bool priority = false,
  }) {
    final existing = _pending[key];
    if (existing != null) return existing.result.future;
    if (_pending.length >= maxPending) return Future.value();
    final request = _ThumbnailRequest(key, load);
    _pending[key] = request;
    if (priority) {
      _queue.addFirst(request);
    } else {
      _queue.add(request);
    }
    _pump();
    return request.result.future;
  }

  void _pump() {
    if (_active || _disposed || _queue.isEmpty) return;
    _active = true;
    unawaited(_run(_queue.removeFirst()));
  }

  Future<void> _run(_ThumbnailRequest request) async {
    Uint8List? bytes;
    try {
      final raw = await request.load();
      if (raw != null &&
          raw.length >= 4 &&
          raw.length <= maxBytes &&
          raw[0] == 255 &&
          raw[1] == 216 &&
          raw[raw.length - 2] == 255 &&
          raw.last == 217) {
        bytes = Uint8List.fromList(raw).asUnmodifiableView();
      }
    } on Object {
      bytes = null;
    }
    if (!_disposed &&
        !request.cancelled &&
        identical(_pending[request.key], request)) {
      _pending.remove(request.key);
      _cache[request.key] = bytes;
      while (_cache.length > maxEntries) {
        _evict(_cache.remove(_cache.keys.first));
      }
    }
    if (!request.result.isCompleted) {
      request.result.complete(request.cancelled || _disposed ? null : bytes);
    }
    _active = false;
    _pump();
  }

  void _evict(Uint8List? bytes) {
    if (bytes != null) unawaited(selectionThumbnailImage(bytes).evict());
  }

  void _invalidate(ThumbnailKey key) {
    _evict(_cache.remove(key));
    final request = _pending.remove(key);
    if (request != null) {
      request.cancelled = true;
      _queue.remove(request);
      if (!request.result.isCompleted) request.result.complete(null);
    }
  }

  void dropIds(Set<String> ids) {
    for (final id in ids) {
      _timings.remove(id);
    }
    for (final key in {
      ..._cache.keys,
      ..._pending.keys,
    }.where((key) => ids.contains(key.id)).toList()) {
      _invalidate(key);
    }
  }

  void dispose() {
    _disposed = true;
    for (final key in {..._cache.keys, ..._pending.keys}.toList()) {
      _invalidate(key);
    }
    _queue.clear();
  }
}
