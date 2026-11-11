import 'package:flutter/material.dart';

/// Independent selection for one media type, shared by A03 and A09.
class MediaProfileChoice extends StatelessWidget {
  const MediaProfileChoice({
    super.key,
    required this.photo,
    required this.compact,
    required this.onChanged,
  });

  final bool photo;
  final bool compact;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final kind = photo ? 'photo' : 'video';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            photo ? 'Фото · JPEG' : 'Видео · H.264',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            ChoiceChip(
              key: ValueKey('$kind-profile-quality'),
              label: Semantics(
                label: photo ? 'Фото: Качество' : 'Видео: Качество',
                excludeSemantics: true,
                child: const Text('Качество'),
              ),
              selected: !compact,
              onSelected: onChanged == null ? null : (_) => onChanged!(false),
            ),
            ChoiceChip(
              key: ValueKey('$kind-profile-compact'),
              label: Semantics(
                label: photo ? 'Фото: Меньший файл' : 'Видео: Меньший файл',
                excludeSemantics: true,
                child: const Text('Меньший файл'),
              ),
              selected: compact,
              onSelected: onChanged == null ? null : (_) => onChanged!(true),
            ),
          ],
        ),
      ],
    );
  }
}
