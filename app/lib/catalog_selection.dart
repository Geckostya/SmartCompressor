import 'package:flutter/services.dart';

/// Keep bridge messages small without limiting the user's selection. Validate
/// bridge identity before staging; native per-file errors remain individual rows.
Future<List<Map<String, Object?>>> resolveCatalogSelection(
  MethodChannel channel,
  List<String> uris, {
  bool Function()? cancelled,
}) async {
  if (uris.isEmpty || uris.toSet().length != uris.length) {
    throw const FormatException('Выберите разные файлы');
  }
  final result = <Map<String, Object?>>[];
  for (var offset = 0; offset < uris.length; offset += 20) {
    if (cancelled?.call() == true) {
      throw StateError('Проверка выбора отменена');
    }
    final batch = uris.skip(offset).take(20).toList();
    final rows = await channel.invokeListMethod<Object?>('catalogResolve', {
      'uris': batch,
    });
    if (rows == null ||
        rows.length != batch.length ||
        rows.any((row) => row is! Map || !batch.contains(row['uri'])) ||
        rows.map((row) => (row! as Map)['uri']).toSet().length !=
            batch.length) {
      throw const FormatException(
        'Выбранные файлы изменились. Откройте выбор снова.',
      );
    }
    final indexed = {
      for (final row in rows)
        (row! as Map)['uri']: (row as Map).cast<String, Object?>(),
    };
    result.addAll(batch.map((uri) => indexed[uri]!));
  }
  return result;
}
