import 'package:flutter/material.dart';

/// Navigation only: controllers and running work stay owned by the workspace.
class WorkspaceNavigation extends StatelessWidget {
  const WorkspaceNavigation({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    required this.labels,
    required this.icons,
    required this.child,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final List<String> labels;
  final List<IconData> icons;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 8 || constraints.maxHeight < 80) {
        return const SizedBox.shrink();
      }
      final wide = constraints.maxWidth >= 840;
      final compact = constraints.maxHeight < 400;
      final largeText = MediaQuery.textScalerOf(context).scale(14) > 20;
      Widget destination(int index) => Semantics(
        selected: selectedIndex == index,
        child: TextButton(
          key: ValueKey('workspace-destination-$index'),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 56),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            backgroundColor: selectedIndex == index
                ? Theme.of(context).colorScheme.surfaceContainerHighest
                : null,
          ),
          onPressed: () => onSelected(index),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icons[index]),
              const SizedBox(height: 4),
              Text(
                labels[index],
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: wide ? 14 : 12),
              ),
            ],
          ),
        ),
      );
      final navigation = Material(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          top: false,
          child: wide
              ? SizedBox(
                  width: 180,
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (var i = 0; i < labels.length; i++) destination(i),
                    ],
                  ),
                )
              : compact
              ? PopupMenuButton<int>(
                  tooltip: 'Разделы',
                  initialValue: selectedIndex,
                  onSelected: onSelected,
                  itemBuilder: (context) => [
                    for (var i = 0; i < labels.length; i++)
                      PopupMenuItem(value: i, child: Text(labels[i])),
                  ],
                  child: SizedBox(
                    height: 56,
                    child: Row(
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: Icon(Icons.menu),
                        ),
                        Expanded(
                          child: Text(
                            labels[selectedIndex],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(4),
                  child: Wrap(
                    children: [
                      for (var i = 0; i < labels.length; i++)
                        SizedBox(
                          width:
                              (constraints.maxWidth - 8) /
                              (largeText ? 2 : labels.length),
                          child: destination(i),
                        ),
                    ],
                  ),
                ),
        ),
      );
      if (wide) {
        return Row(
          children: [
            navigation,
            const VerticalDivider(width: 1),
            Expanded(child: child),
          ],
        );
      }
      return Column(
        children: [
          Expanded(child: child),
          const Divider(height: 1),
          navigation,
        ],
      );
    },
  );
}
