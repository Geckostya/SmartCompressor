import 'package:flutter/material.dart';

const background = Color(0xff10171e);
const surface = Color(0xff17232e);
const line = Color(0xff344652);
const ink = Color(0xffeef4f7);
const muted = Color(0xffb6c4cf);
const accent = Color(0xff66e1c0);
const waiting = Color(0xfff2bf6c);

void main() => runApp(const QueuePreview());

class QueuePreview extends StatelessWidget {
  const QueuePreview({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Очередь · SmartCompressor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: const ColorScheme.dark(
          primary: accent,
          surface: surface,
          onSurface: ink,
          outline: line,
        ),
        scaffoldBackgroundColor: background,
        useMaterial3: true,
      ),
      home: const QueueScreen(),
    );
  }
}

class QueueScreen extends StatefulWidget {
  const QueueScreen({super.key});

  @override
  State<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<QueueScreen> {
  bool cancelled = false;

  Future<void> confirmCancellation() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отменить задание?'),
        content: const Text(
          'Обработка остановится. Оригиналы и уже сохранённые копии останутся на месте.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Продолжить работу'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Подтвердить отмену'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      setState(() => cancelled = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 800;
            final files = QueuePanel(
              title: 'Файлы',
              children: [
                const QueueFile(
                  'IMG_0241.jpg',
                  'Сохранено на телефоне',
                  accent,
                ),
                const Divider(color: line, height: 24),
                const QueueFile(
                  'VID_0242.mp4',
                  'Готово на ПК · ожидает возврата',
                  waiting,
                ),
                const Divider(color: line, height: 24),
                QueueFile(
                  'VID_0243.mp4',
                  cancelled ? 'Отменено' : 'Обработка на ПК · 62%',
                  muted,
                ),
              ],
            );
            final progress = QueuePanel(
              title: cancelled ? 'Задание отменено' : 'Ход задания',
              children: [
                if (!cancelled) ...[
                  const Text('VID_0243.mp4 · 62%'),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: .62,
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(8),
                    backgroundColor: line,
                    semanticsLabel: 'Обработка VID_0243.mp4',
                  ),
                  const SizedBox(height: 12),
                ],
                const Text(
                  '1 из 3 файлов сохранён на телефоне.',
                  style: TextStyle(color: muted),
                ),
                if (!cancelled) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.only(left: 12),
                    decoration: const BoxDecoration(
                      border: Border(
                        left: BorderSide(color: waiting, width: 3),
                      ),
                    ),
                    child: const Text(
                      'Компьютер вернёт готовые файлы при восстановлении связи с телефоном.',
                      style: TextStyle(color: muted),
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: confirmCancellation,
                    child: const Text('Отменить задание'),
                  ),
                ],
              ],
            );
            return SingleChildScrollView(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1120),
                  child: Padding(
                    padding: EdgeInsets.all(wide ? 40 : 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'SmartCompressor',
                          style: TextStyle(
                            color: accent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Очередь обработки',
                          style: TextStyle(
                            fontSize: wide ? 40 : 28,
                            fontWeight: FontWeight.bold,
                            height: 1.15,
                          ),
                        ),
                        const Text(
                          'Задание № 024 · 3 файла · Исполнитель: Studio-PC',
                          style: TextStyle(color: muted),
                        ),
                        const SizedBox(height: 20),
                        if (wide)
                          Row(
                            key: const Key('wide-queue'),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 3, child: files),
                              const SizedBox(width: 16),
                              Expanded(flex: 2, child: progress),
                            ],
                          )
                        else
                          Column(
                            key: const Key('narrow-queue'),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              files,
                              const SizedBox(height: 16),
                              progress,
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class QueuePanel extends StatelessWidget {
  const QueuePanel({required this.title, required this.children, super.key});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surface,
        border: Border.all(color: line),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

class QueueFile extends StatelessWidget {
  const QueueFile(this.name, this.status, this.color, {super.key});

  final String name;
  final String status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(status, style: TextStyle(color: color)),
      ],
    );
  }
}
