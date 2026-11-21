import 'package:flutter/services.dart';

import 'local_jobs.dart';
import 'catalog_selection.dart';

enum MediaKind { all, image, video }

enum MediaSort { largest, newest }

class MediaEntry {
  const MediaEntry({
    required this.uri,
    required this.name,
    required this.mime,
    this.bytes,
    this.modified,
    this.durationMs,
    this.aliases = const [],
  });

  final String uri;
  final String name;
  final String mime;
  final int? bytes;
  final int? modified;
  final int? durationMs;
  final List<String> aliases;

  factory MediaEntry.fromMap(Map<Object?, Object?> row) {
    final uri = row['uri'];
    final name = row['name'];
    final mime = row['mime'];
    if (uri is! String ||
        Uri.tryParse(uri)?.scheme != 'content' ||
        name is! String ||
        mime is! String) {
      throw const FormatException('Invalid media catalog entry');
    }
    int? positive(Object? value) => value is int && value >= 0 ? value : null;
    return MediaEntry(
      uri: uri,
      name: name,
      mime: mime,
      bytes: positive(row['bytes']),
      modified: positive(row['modified']),
      durationMs: positive(row['durationMs']),
      aliases:
          (row['aliases'] as List?)?.whereType<String>().toList() ?? const [],
    );
  }
}

class CatalogPage {
  const CatalogPage({required this.items, required this.hasMore});
  final List<MediaEntry> items;
  final bool hasMore;
}

class CatalogAccess {
  const CatalogAccess({required this.images, required this.videos});
  final String images;
  final String videos;
  bool get any => images != 'denied' || videos != 'denied';
  bool get full => images == 'full' && videos == 'full';
  bool get limited => any && !full;

  factory CatalogAccess.fromMap(Map<Object?, Object?> row) {
    String access(Object? value) =>
        value == 'full' || value == 'limited' ? value! as String : 'denied';
    return CatalogAccess(
      images: access(row['images']),
      videos: access(row['videos']),
    );
  }
}

/// This is a historical URI association, never proof of current file contents.
class CatalogHistory {
  const CatalogHistory({
    required this.label,
    required this.detail,
    this.digest,
  });
  final String label;
  final String detail;
  final String? digest;
}

Map<String, CatalogHistory> catalogHistory(Iterable<LocalItem> visibleItems) {
  final result = <String, CatalogHistory>{};
  for (final item in visibleItems) {
    if (item.attempt == null) continue;
    final successfulCompression =
        item.phase == LocalPhase.saved &&
        item.savedUri != null &&
        item.sourceBytes != null &&
        item.outputBytes != null &&
        item.outputBytes! > 0 &&
        item.outputBytes! < item.sourceBytes! &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(item.sourceSha256 ?? '') &&
        RegExp(r'^[a-f0-9]{64}$')
            .hasMatch(item.data['resultSha256'] as String? ?? '');
    final source = item.data['uri'];
    if (source is String && item.phase == LocalPhase.saved) {
      result[source] = CatalogHistory(
        digest: successfulCompression ? item.sourceSha256 : null,
        label: 'Есть запись о сжатии',
        detail:
            'По этому адресу раньше сжимали файл. Содержимое могло '
            'измениться; наличие прежней копии сейчас не проверено.',
      );
    }
    final output = item.savedUri;
    if (output != null && item.phase == LocalPhase.saved) {
      result[output] = CatalogHistory(
        digest: successfulCompression
            ? item.data['resultSha256'] as String?
            : null,
        label: 'Записан как результат',
        detail:
            'Этот адрес сохранён в истории как результат SmartCompressor. '
            'Повторное сжатие может ухудшить качество. Содержимое сейчас '
            'не сверено с прежней копией.',
      );
    }
  }
  return Map.unmodifiable(result);
}

CatalogHistory? historyForMedia(
  MediaEntry entry,
  Map<String, CatalogHistory> history,
) {
  for (final uri in [entry.uri, ...entry.aliases]) {
    final match = history[uri];
    if (match != null) return match;
  }
  return null;
}

/// Unlike a catalog URI association this compares staged bytes. It says
/// nothing about whether an older published copy is still available.
String? verifiedCompressionHistory(
  LocalItem selection,
  Iterable<LocalItem> visibleItems,
) {
  final digest = selection.sourceSha256;
  if (digest == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
    return null;
  }
  final saved = visibleItems.where(
    (item) =>
        item.id != selection.id &&
        item.attempt != null &&
        item.phase == LocalPhase.saved,
  );
  if (saved.any((item) => item.data['resultSha256'] == digest)) {
    return 'Это ранее созданная копия SmartCompressor. '
        'Повторное сжатие может ухудшить качество.';
  }
  if (saved.any((item) => item.sourceSha256 == digest)) {
    return 'Такой файл уже сжимали: содержимое совпало с историей. '
        'Прежняя копия сейчас не проверялась.';
  }
  return null;
}

class MediaCatalog {
  const MediaCatalog();
  static const _channel = MethodChannel('smartcompressor/media');

  Future<CatalogAccess> access() async => CatalogAccess.fromMap(
    await _channel.invokeMapMethod<Object?, Object?>('catalogAccess') ?? {},
  );

  Future<CatalogAccess> requestAccess() async => CatalogAccess.fromMap(
    await _channel.invokeMapMethod<Object?, Object?>('requestCatalogAccess') ??
        {},
  );

  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'catalogPage',
      {'kind': kind.name, 'sort': sort.name, 'offset': offset, 'limit': 60},
    );
    return CatalogPage(
      items: (result?['items'] as List? ?? const [])
          .map((row) => MediaEntry.fromMap(row as Map))
          .toList(),
      hasMore: result?['hasMore'] == true,
    );
  }

  Future<Uint8List?> thumbnail(String uri) =>
      _channel.invokeMethod<Uint8List>('catalogThumbnail', {'uri': uri});

  Future<void> preview(MediaEntry entry) =>
      _channel.invokeMethod<void>('catalogPreview', {'uri': entry.uri});

  Future<bool> matchesHistory(MediaEntry entry, CatalogHistory history) async {
    final digest = history.digest;
    if (digest == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      return false;
    }
    return await _channel.invokeMethod<bool>('catalogHistoryMatch', {
          'uri': entry.uri,
          'sha256': digest,
        }) ==
        true;
  }

  Future<void> cancelHistoryChecks() =>
      _channel.invokeMethod<void>('cancelCatalogChecks');

  Future<List<Map<String, Object?>>> resolve(
    List<String> uris, {
    bool Function()? cancelled,
  }) async {
    return resolveCatalogSelection(_channel, uris, cancelled: cancelled);
  }
}
