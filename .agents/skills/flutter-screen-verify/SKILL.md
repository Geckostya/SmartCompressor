---
name: flutter-screen-verify
description: Verify a changed SmartCompressor Flutter screen on Android and Windows using an approved HTML reference, representative states, device screenshots, and Flutter tests.
---

# Проверка экрана SmartCompressor

1. Прочитай `AGENTS.md`, `ObsidianDocs/docs/03-Screens.md` и `ObsidianDocs/docs/12-Design-system.md`. Примени `better-design` к проверяемому экрану. Для визуальной сверки используй согласованный HTML-прототип и его токены.
2. Выбери состояния по критериям задачи. Подготовь одинаковые тестовые данные для Android и Windows. Для очереди проверь длинные имена, прогресс и отказ, если эти состояния затронуты.
3. Из корня проекта запусти `powershell -NoProfile -File app/tool/verify-flutter.ps1`. Для проверок на устройстве перейди в `app`, получи список через `flutter devices` и запусти целевой `flutter test integration_test -d <id>` на каждой доступной платформе.
4. Перед снимком дождись маркера нужного состояния. На Android используй ADB или Android CLI, когда в кадре важны элементы ОС. На сопоставимой ширине сравни с HTML иерархию, размеры, читаемость, основные действия и обрезку. При исправлении повтори то же состояние и параметры окна.
5. Укажи платформы, состояния, результаты команд и пути к кадрам. Если устройство или согласованный HTML недоступны, запиши, какую проверку пропустил.
