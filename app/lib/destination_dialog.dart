import 'package:flutter/material.dart';

import 'app_settings.dart';
import 'gallery_destination.dart';

typedef GalleryVolumeLoader = Future<List<Map<String, String>>> Function();

Future<GalleryDestination?> showGalleryDestination(
  BuildContext context, {
  required GalleryDestination current,
  required String mime,
  GalleryVolumeLoader? loadVolumes,
  bool changingAttempt = false,
}) => showDialog<GalleryDestination>(
  context: context,
  builder: (context) => _DestinationDialog(
    current: current,
    mime: mime,
    loadVolumes: loadVolumes,
    changingAttempt: changingAttempt,
  ),
);

class _DestinationDialog extends StatefulWidget {
  const _DestinationDialog({
    required this.current,
    required this.mime,
    this.loadVolumes,
    this.changingAttempt = false,
  });
  final GalleryDestination current;
  final String mime;
  final GalleryVolumeLoader? loadVolumes;
  final bool changingAttempt;

  @override
  State<_DestinationDialog> createState() => _DestinationDialogState();
}

class _DestinationDialogState extends State<_DestinationDialog> {
  final form = GlobalKey<FormState>();
  late final TextEditingController album;
  late String volume;
  late String parent;
  late Future<List<Map<String, String>>> volumes;

  @override
  void initState() {
    super.initState();
    album = TextEditingController(text: widget.current.album);
    volume = widget.current.volume;
    parent = widget.current.parent;
    volumes = widget.loadVolumes?.call() ?? _loadVolumes();
  }

  Future<List<Map<String, String>>> _loadVolumes() async {
    final rows = await AppSettings.channel.invokeListMethod<Object?>(
      'galleryVolumes',
    );
    if (rows == null) throw const FormatException('Missing gallery volumes');
    return rows.map((row) {
      if (row is! Map || row['id'] is! String || row['name'] is! String) {
        throw const FormatException('Invalid gallery volumes');
      }
      return {'id': row['id'] as String, 'name': row['name'] as String};
    }).toList();
  }

  @override
  void dispose() {
    album.dispose();
    super.dispose();
  }

  void _submit(bool available) {
    if (!available || !form.currentState!.validate()) return;
    final selected = GalleryDestination(
      volume: volume,
      parent: parent,
      album: album.text,
    );
    selected.validateFor(widget.mime);
    Navigator.pop(context, selected);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: volumes,
    builder: (context, snapshot) {
      final rows = snapshot.data ?? const <Map<String, String>>[];
      final available = rows.any((row) => row['id'] == volume);
      final photo = widget.mime == 'image/jpeg';
      return AlertDialog(
        scrollable: true,
        title: Text(photo ? 'Место для фото' : 'Место для видео'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (snapshot.connectionState != ConnectionState.done)
                const LinearProgressIndicator(
                  semanticsLabel: 'Читаем список накопителей',
                ),
              if (snapshot.hasError || (snapshot.hasData && rows.isEmpty)) ...[
                const Text('Нет доступного списка накопителей. Повторите.'),
                TextButton(
                  onPressed: () {
                    final next = widget.loadVolumes?.call() ?? _loadVolumes();
                    setState(() {
                      volumes = next;
                    });
                  },
                  child: const Text('Повторить'),
                ),
              ],
              if (rows.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  initialValue: volume,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Накопитель'),
                  items: [
                    for (final row in rows)
                      DropdownMenuItem(
                        value: row['id'],
                        child: Text(
                          row['name']!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (!available)
                      DropdownMenuItem(
                        value: volume,
                        enabled: false,
                        child: const Text(
                          'Прежний накопитель недоступен',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => volume = value);
                  },
                ),
                const SizedBox(height: 8),
              ],
              DropdownButtonFormField<String>(
                initialValue: parent,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Раздел галереи'),
                items: [
                  for (final value in [photo ? 'Pictures' : 'Movies', 'DCIM'])
                    DropdownMenuItem(
                      value: value,
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => parent = value);
                },
              ),
              const SizedBox(height: 8),
              TextFormField(
                key: const Key('destination-album'),
                autovalidateMode: AutovalidateMode.onUserInteraction,
                controller: album,
                decoration: const InputDecoration(
                  labelText: 'Имя альбома',
                  errorMaxLines: 3,
                ),
                validator: (value) =>
                    GalleryDestination.albumError(value ?? ''),
                onChanged: (_) => setState(() {}),
                onFieldSubmitted: (_) => _submit(available),
              ),
              const SizedBox(height: 8),
              Text('$parent/${album.text}/'),
              const SizedBox(height: 8),
              Text(
                widget.changingAttempt
                    ? 'Меняем место только для этой готовой копии. Профиль и настройки новых запусков не изменятся. Уже опубликованную копию подтвердим в прежнем месте.'
                    : 'Альбом для новых запусков. Уже запущенные задания сохраняют прежнее место.',
              ),
              if (rows.isNotEmpty && !available)
                const Text(
                  'Подключите прежний накопитель или выберите доступный.',
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const Key('save-destination'),
            onPressed: available ? () => _submit(true) : null,
            child: const Text('Сохранить'),
          ),
        ],
      );
    },
  );
}
