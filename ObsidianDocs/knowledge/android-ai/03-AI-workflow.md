# Разработка Flutter + Dart с Codex на Windows

[Карта базы](README.md) · Проверка источников **5 ноября 2026 года**

## 1. Резюме

В SmartCompressor этот процесс уже начат. Каркас, локальная команда проверки и CI описаны в [README приложения](../../../app/README.md). Для дизайна используем `better-design`, для проверки изменённых Flutter-экранов — [`flutter-screen-verify`](../../../.agents/skills/flutter-screen-verify/SKILL.md). Примеры конфигураций ниже служат справочником для новых проектов.

- Начните с **Codex по существующей подписке, Flutter SDK, Android Emulator и ADB**. Этого достаточно для редактирования, анализа, сборки, запуска, получения PNG и прогона тестов на Windows. Первое вложение в автоматизацию — одна воспроизводимая команда проверки и один сценарий, который открывает нужный экран с известными данными. [Flutter CLI](https://docs.flutter.dev/reference/flutter-cli) · [ADB](https://developer.android.com/tools/adb) · [Вход в Codex](https://learn.chatgpt.com/docs/auth)
- Для Flutter уже есть **официальные навыки** по архитектуре, адаптивности, маршрутам, тестам и отладке. Подключите несколько конкретных процедур. Привязку к компонентам вашего приложения, визуальные критерии и порядок сохранения доказательств лучше оформить своим навыком. [Flutter AI setup](https://docs.flutter.dev/ai/get-started) · [Навыки Codex](https://learn.chatgpt.com/docs/build-skills)
- **Dart & Flutter MCP** стоит добавить для работы с живым приложением и зависимостями. Он видит Dart-символы, ошибки и дерево виджетов, умеет hot reload и предоставляет Flutter Driver с отдельными условиями. **ADB** даёт кадр реального экрана вместе с системными окнами. **Android CLI** добавляет более удобную агенту диагностику Android и официальный плагин Codex. [Dart MCP](https://github.com/dart-lang/ai/blob/dart_mcp_server-v1.2.2/pkgs/dart_mcp_server/README.md) · [Android CLI](https://developer.android.com/tools/agents/android-cli)
- Цикл **правка → эмулятор → PNG → визуальная оценка → правка** можно вести в одной локальной сессии. Воспроизводимость даёт тестовый вход, фиксированные условия съёмки и проверяемые критерии. Семантика и golden-тесты отвечают за конкретные регрессии. Визуальная оценка агента помогает найти проблемы и подготовить diff для владельца.
- Для коммерческого выпуска оставьте подпись и публикацию отдельному доверенному процессу. Начните с GitHub Actions для PR и ручной загрузки подписанного AAB во внутренний трек. Добавьте Fastlane или Codemagic при повторяемых релизах. [Flutter Android release](https://docs.flutter.dev/deployment/android) · [Play App Signing](https://developer.android.com/studio/publish/app-signing)

**Док.** — функция или команда сверена с документацией либо кодом владельца. **Демо** — опубликованный пример автора с указанным охватом. **Проект** — предлагаемая процедура или конфигурация. Даты HEAD и релизов получены из GitHub. Тарифы SaaS сверяйте для своего аккаунта. [Архив Flutter SDK](https://docs.flutter.dev/release/archive)

## 2. Самые полезные инструменты

| Категория | Инструмент и конкретная польза | Зрелость, Codex, стоимость | Решение |
| --- | --- | --- | --- |
| Agent Skills | Официальные Flutter/Dart навыки дают агенту узкие процедуры по запросу | Официальные репозитории, BSD-3-Clause, локальные файлы | Must-have, выборочно. [Установка](https://docs.flutter.dev/ai/get-started) |
| MCP | Dart & Flutter MCP добавляет live diagnostics, семантику Dart и работу с VM | 1.2.2, STDIO, BSD-3-Clause | Useful после smoke. [Релиз](https://github.com/dart-lang/ai/releases/tag/dart_mcp_server-v1.2.2) |
| Разработка | Flutter/Dart CLI, Analyzer и DevTools дают сборку, диагностику и профили | Официальный SDK, свободный, shell на Windows | Must-have. [CLI](https://docs.flutter.dev/reference/flutter-cli) · [DevTools](https://docs.flutter.dev/tools/devtools) |
| Android | Emulator и ADB загружают APK, выполняют действия, сохраняют кадры и логи | Штатные SDK tools, локально, без платы за вызовы | Must-have. [Emulator](https://developer.android.com/studio/run/emulator-commandline) · [ADB](https://developer.android.com/tools/adb) |
| Android | Android CLI и его skill дают JSON дерева, аннотированные кадры и управление AVD | Официальный развивающийся CLI, Windows x64, локальные команды. Облачные функции зависят от сервиса | Useful после базового ADB. [Команды](https://developer.android.com/tools/agents/android-cli/commands) · [Плагин](https://developer.android.com/tools/agents/android-cli/agent-plugins) |
| UI/UX | Material 3, Flutter ThemeData и компоненты проекта дают воспроизводимую дизайн-систему | SDK, агент редактирует обычный Dart | Must-have. [Material](https://docs.flutter.dev/ui/design/material) · [Adaptive UI](https://docs.flutter.dev/ui/adaptive-responsive) |
| UI/UX | Figma MCP передаёт структуру, изображение и переменные выбранного узла | Официальный remote MCP и плагин Codex, квоты и seat Figma | Optional при наличии макетов. [Figma MCP](https://developers.figma.com/docs/figma-mcp-server/) · [Доступ](https://developers.figma.com/docs/figma-mcp-server/rate-limits-access/) |
| QA | flutter_test, goldens, integration_test проверяют логику, виджеты и маршрут | Встроенный стек Flutter, CLI, без отдельной платы | Must-have для логики и UI, goldens выборочно. [Flutter testing](https://docs.flutter.dev/testing/overview) |
| QA | Maestro проверяет установленное приложение через Android Semantics и системные UI | CLI 2.12.1, Apache-2.0, Windows, локальный shell. Cloud отдельно | Useful для внешнего smoke. [Flutter](https://docs.maestro.dev/get-started/supported-platform/flutter) · [Релиз](https://github.com/mobile-dev-inc/Maestro/releases/tag/cli-2.12.1) |
| QA | OSV-Scanner читает pubspec.lock или package_config.json и ищет известные уязвимости | 2.7.0, Apache-2.0, Windows/CI | Useful в CI. [Lockfiles](https://google.github.io/osv-scanner/supported-languages-and-lockfiles/) · [Релизы](https://github.com/google/osv-scanner/releases) |
| Workflow | Codex, AGENTS.md и Git worktrees дают правила проекта и изоляцию изменений | Windows CLI/desktop, подписка с лимитами или API по отдельному биллингу | Must-have Codex и правила. Worktrees по необходимости. [Правила](https://learn.chatgpt.com/docs/agent-configuration/agents-md) · [Worktrees](https://learn.chatgpt.com/docs/environments/git-worktrees) |
| Release | GitHub Actions собирает точный commit и хранит логи/артефакты, Play Console принимает AAB | Managed или свой runner, квота и платные минуты по плану, Play отдельно | Recommended. [Actions](https://docs.github.com/en/actions) · [Загрузка AAB](https://developer.android.com/studio/publish/upload-bundle) |
| Release | Fastlane supply или Codemagic автоматизируют повторную загрузку и продвижение | Fastlane MIT и свой runner, Codemagic SaaS с минутами/планом | Optional, один путь. [Supply](https://docs.fastlane.tools/actions/supply/) · [Codemagic](https://docs.codemagic.io/yaml-publishing/google-play/) |

## 3. Каталог проверенных Agent Skills

**Типы интеграций.** `SKILL.md` с YAML `name` и `description` описывает загружаемую по задаче процедуру. Рядом могут быть примеры, скрипты и справочники. `AGENTS.md` передаёт постоянно действующие инструкции. Prompt описывает конкретную задачу. MCP предоставляет вызываемые операции. CLI выполняет команды. Плагин может поставлять навыки и MCP одним пакетом. Формат навыка переносим, доступные инструменты и shell команды зависят от агента и ОС. [Agent Skills specification](https://agentskills.io/specification) · [Flutter AI tooling](https://docs.flutter.dev/ai/tools)

### Установка и актуальность

| Код | Источник и состояние на дату проверки | Подключение и переносимость |
| --- | --- | --- |
| F | [flutter/agent-plugins](https://github.com/flutter/agent-plugins/commit/b7d5a0be4195b82fe073620fb52f594b0809eacf), HEAD 04.11.2026, BSD-3-Clause. Latest GitHub Release относится к лентеру, не ко всему каталогу | Официальные плагины Codex/Claude Code/Cursor, либо папки в .agents/skills. Вручную копируйте весь каталог выбранного навыка, включая файлы по относительным ссылкам. |
| D | [dart-lang/skills](https://github.com/dart-lang/skills/commit/fa691671fda391ea1d1f8c7ae61bddc03348ec85), HEAD 04.11.2026, BSD-3-Clause, отдельного latest release нет | Установка папками, либо официальный каталог F, в котором есть копии Dart skills. Держите одну версию каждого имени. |
| Z | [zakariaf/Flutter-Skills](https://github.com/zakariaf/Flutter-Skills/commit/e073e5ea10c963d2c52ab1e423bd314c28a56154), HEAD 23.09.2026, [v1.0.0](https://github.com/zakariaf/Flutter-Skills/releases/tag/v1.0.0) от 17.09, MIT | Выборочно переносите в .agents/skills после ревью. Часть shell gates рассчитана на Bash и конкретную структуру проекта. Для Windows адаптировать или запускать на совместимом runner. |
| R | [serverpod/skills-registry](https://github.com/serverpod/skills-registry/commit/8e1512102719e84bdec752dfe3de4770792f3022), HEAD 07.03.2026, BSD-3-Clause, отдельного latest release нет | Копировать конкретный вложенный Riverpod skill. Сверять API с версией из pubspec.lock. Содержимое читается в Codex/Claude Code/Cursor, запуск отдельного агента не нужен. |
| C | [ChunkyTofuStudios/flutter-skills](https://github.com/ChunkyTofuStudios/flutter-skills/commit/5db2b8ca817b0163deac5c5a09adda80dc62652c), HEAD 02.05.2026, MIT, отдельного latest release нет | Копировать каталог вместе с ресурсами. Инструкции shell и зависимости на вспомогательные инструменты проверять в Windows. |
| O | [openai/plugins](https://github.com/openai/plugins/commit/b767f8fa3be1a22b093127dd59956c91ecffca9d), HEAD 03.11.2026, отдельного latest release нет, GitHub API не классифицирует лицензию корня | Источник для проверки процедуры Android QA. Если плагин доступен в каталоге Codex, использовать штатное подключение. Для вендоринга проверить условия пакета и портировать пути и примеры shell. |

Команды из официального Flutter setup. Это установка всего официального плагина, включая MCP. Для минимального варианта достаточно вручную положить выбранные папки из закреплённого коммита в `<repo>/.agents/skills/`. После запуска нового чата проверьте, что Codex видит нужное имя, и вызовите навык явно через `$имя-навыка`. Аналогичное содержимое в Claude Code и Cursor доступно через официальный плагин, при ручном переносе используйте пути этих клиентов. Правила приложения храните в `AGENTS.md`. [Flutter setup](https://docs.flutter.dev/ai/get-started) · [Codex skills](https://learn.chatgpt.com/docs/build-skills) · [Codex AGENTS.md](https://learn.chatgpt.com/docs/agent-configuration/agents-md)

~~~powershell
codex plugin marketplace add flutter/agent-plugins
codex plugin add dart-flutter@dart-flutter
codex plugin list
~~~

| Навык и SKILL.md | Содержание и оценка | Приоритет / установка | Последний коммит файла |
| --- | --- | --- | --- |
| [flutter-apply-architecture-best-practices](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-apply-architecture-best-practices/SKILL.md) | View/ViewModel и Repository/Service, примеры слоёв и шаги фичи. Domain layer вводится по необходимости. Полезен как образец границ и тестируемых зависимостей. | Must-have F | 21.04.2026 |
| [flutter-build-responsive-layout](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-build-responsive-layout/SKILL.md) | Примеры LayoutBuilder и ограниченной ширины, constraints и изменение структуры по доступному месту. Добавьте размеры, темы и text scale своего проекта. | Must-have F | 21.04.2026 |
| [flutter-fix-layout-issues](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-fix-layout-issues/SKILL.md) | Разбор RenderFlex и unbounded constraints, примеры ListView/Column и TextField/Row. Для runtime пути нужен Dart MCP и активный DTD. | Useful F | 21.04.2026 |
| [flutter-add-widget-test](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-add-widget-test/SKILL.md) | Структура теста, WidgetTester, finders и взаимодействия. Хорошая основа, отдельно задайте обязательные негативные случаи. | Must-have F | 21.04.2026 |
| [flutter-add-integration-test](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-add-integration-test/SKILL.md) | Пример integration_test, host/perf drivers, перевод разведки MCP в тест. Возьмите новый маршрут на integration_test. Flutter Driver extension подключайте отдельно для live-эксперимента. | Useful F | 21.04.2026 |
| [flutter-setup-declarative-routing](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-setup-declarative-routing/SKILL.md) | go_router, ShellRoute, Android deep links и проверка маршрутов. Полезен при вложенной навигации и входах извне. | Useful F | 21.04.2026 |
| [flutter-add-widget-preview](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-add-widget-preview/SKILL.md) | Аннотации preview, темы и параметры компонента. Удобен для изолированных состояний. Previewer рендерит в веб-среде, полноценно проверяйте Android отдельно. | Optional F | 21.10.2026 |
| [flutter-use-http-package](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-use-http-package/SKILL.md) | REST, обработка статусов и фоновый parsing. Адаптировать к существующему клиенту, контракту отмены и политике retry. | Useful F | 08.05.2026 |
| [dart-use-pattern-matching](https://github.com/flutter/agent-plugins/blob/main/skills/dart-use-pattern-matching/SKILL.md) | Деструктуризация, sealed states, exhaustiveness, примеры упрощения ветвлений и валидации JSON. | Useful F/D | 19.10.2026 |
| [dart-add-unit-test](https://github.com/dart-lang/skills/blob/main/skills/dart-add-unit-test/SKILL.md) | package:test, структура и примеры тестов/Mockito. Ручной fake для малой границы обычно проще, тестируйте крайние случаи. | Must-have D/F | 03.08.2026 |
| [dart-run-static-analysis](https://github.com/dart-lang/skills/blob/main/skills/dart-run-static-analysis/SKILL.md) | analysis_options.yaml, диагностика, механические фиксы. Перед массовым применением смотреть dart fix --dry-run и diff. | Useful D/F | 11.05.2026 |
| [dart-resolve-package-conflicts](https://github.com/dart-lang/skills/blob/main/skills/dart-resolve-package-conflicts/SKILL.md) | Ограничения SDK, транзитивные версии и lockfile. Не включать удаление lockfile в обычный путь для приложения. | Useful D/F | 11.05.2026 |
| [dart-fix-runtime-errors](https://github.com/dart-lang/skills/blob/main/skills/dart-fix-runtime-errors/SKILL.md) | Описание обещает runtime MCP, прочитанное тело сосредоточено на анализе типов и dart fix. Для runtime использовать явную процедуру DTD → ошибки → воспроизведение. | Avoid как runtime skill D/F | 11.05.2026 |
| [dart-setup-ffi-assets](https://github.com/flutter/agent-plugins/blob/main/skills/dart-setup-ffi-assets/SKILL.md) | Примеры build/link hooks и сборки C/C++ code assets. Выбирать только после проверки ABI, native toolchain и условий распространения библиотеки. | Optional F/D | 14.07.2026 |
| [riverpod-testing](https://github.com/serverpod/skills-registry/blob/main/skills/riverpod/riverpod-testing/SKILL.md) | ProviderContainer, overrides, фейки и проверка состояния. Хороший узкий рецепт при уже выбранном Riverpod. Для Bloc брать [документацию тестов](https://bloclibrary.dev/testing/) и примеры проекта. | Useful R | 07.03.2026 |
| [flutter-expert](https://github.com/Jeffallan/claude-skills/blob/078a25cc5bfd8011459be7b91d004e900c1d02d3/skills/flutter-expert/SKILL.md) | Навык общего назначения с отдельными справочниками для Riverpod, Bloc/Cubit, GoRouter, widgets и performance. Достаточно взять справочник выбранного стека и сверить примеры с pubspec.lock. | Optional, MIT. Из upstream [v0.4.20](https://github.com/Jeffallan/claude-skills/releases/tag/v0.4.20) или закреплённого HEAD копировать папку целиком в .agents/skills. Базовый рецепт переносим в Codex/Claude/Cursor. | 03.10.2026 |
| [design-system-structure](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/design-system-structure/SKILL.md) | Токены, ThemeExtension, шрифты, контраст и reduced motion, references и shell gates. Уберите из адаптации жёсткий запрет seed color и правила, которым ваша тема не следует. | Useful Z после адаптации | 17.08.2026 |
| [widget-golden-and-a11y-testing](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/widget-golden-and-a11y-testing/SKILL.md) | Примеры harness и a11y, матрица viewport/DPR/text scale, шрифты, запрет случайного обновления эталона. Сильный прикладной материал, shell gate нужно адаптировать. | Useful Z | 17.08.2026 |
| [flutter-performance](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/flutter-performance/SKILL.md) | Профилирование, lazy lists, decode size, rebuilds и isolates. Использовать как набор гипотез и подтверждать trace. Riverpod-правила относятся к проектам с Riverpod. | Useful Z | 21.07.2026 |
| [persistence-drift](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/persistence-drift/SKILL.md) | DAO, ограничения SQL, миграции, WAL, проверяемое восстановление, справочники и Bash gates. Возьмите тесты миграций и сценарий recovery, схему и soft-delete выбирайте по продукту. | Optional Z | 17.08.2026 |
| [service-boundary-and-native](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/service-boundary-and-native/SKILL.md) · [local-notifications-scheduler](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/local-notifications-scheduler/SKILL.md) | Первый даёт контракт канала, typed outcomes и round-trip тест. Второй разбирает идемпотентное планирование, DST, reboot и exact alarms. Оба содержат project-specific правила и shell checks. | Optional Z | 17.08.2026 / 21.07.2026 |
| [release-and-store-shipping](https://github.com/zakariaf/Flutter-Skills/blob/main/skills/release-and-store-shipping/SKILL.md) | Версии, подпись, символы, real-device smoke, Android/iOS references и скрипты. Play policy и AGP сверять отдельно перед релизом. | Useful Z как материал для чек-листа | 26.08.2026 |
| [android-emulator](https://github.com/ChunkyTofuStudios/flutter-skills/blob/main/skills/android-emulator/SKILL.md) · [design-polish](https://github.com/ChunkyTofuStudios/flutter-skills/blob/main/skills/design-polish/SKILL.md) | Run, capture, UI tree и действия, затем референс → правки → визуальная проверка. Второй ожидает evaluator subagent, поэтому для Codex переносите саму рубрику и заменяйте вызов независимым review. | Optional C после проверки скриптов | 26.04.2026 / 27.04.2026 |
| [android-emulator-qa](https://github.com/openai/plugins/blob/main/plugins/test-android-apps/skills/android-emulator-qa/SKILL.md) | ADB, семантическое дерево, скриншоты, логи и Python helpers для UI XML. Полезен для Android независимо от Flutter. Примеры с /tmp и shell-редиректами адаптировать для PowerShell. | Useful O | 24.03.2026 |
| [android-cli](https://github.com/android/android-cli-plugin/blob/main/plugins/android-cli-codex/skills/android-cli/SKILL.md) | Официальный текст процедуры Google, device/AVD, экран, дерево, Journeys и Android knowledge. Поставляется [плагином Codex](https://github.com/android/android-cli-plugin). | Useful, официальный плагин, Apache-2.0, Windows x64, frontmatter от 16.10.2026 | 04.11.2026 |

В первой колонке даны ссылки на конкретные файлы SKILL.md. Даты в последней колонке получены из Git-истории этих файлов. Даты HEAD в таблице установки отражают состояние репозитория целиком. При вендоринге закрепляйте проверенный commit SHA. Если зависимость поставляет собственные навыки, сначала выполните `flutter pub get`, затем запустите `dart run skills@ get` в корне и выберите нужное. Это отдельный Dart CLI для package skills. Проверяйте фактическое происхождение и версию, особенно если копируете навыки из стороннего реестра. [Package skills](https://dart.dev/ai/package-skills)

Навыки по архитектуре, state и routing не определяют выбор библиотек автоматически. Для одного экрана можно начать с существующего подхода или ChangeNotifier. Riverpod и Bloc оправданы, когда проект уже выигрывает от управления зависимостями, сложного состояния и тестовых замен. Для Android permissions, lifecycle, background work и конкретных гарантий повторного запуска храните свой рецепт с проверками на реальном устройстве. [Flutter architecture](https://docs.flutter.dev/app-architecture/guide) · [Android runtime permissions](https://developer.android.com/training/permissions/requesting) · [WorkManager](https://developer.android.com/topic/libraries/architecture/workmanager)


## 4. MCP и интеграции Flutter

### Dart & Flutter MCP 1.2.2

Проверяйте фактический `tools/list` с вашим SDK и MCP-клиентом. Сервер запускается Dart CLI по STDIO. Для анализа проекта и LSP клиент должен передать MCP roots. Список инструментов в ветке main может опережать stable SDK. [README 1.2.2](https://github.com/dart-lang/ai/blob/dart_mcp_server-v1.2.2/pkgs/dart_mcp_server/README.md) · [Codex MCP](https://learn.chatgpt.com/docs/extend/mcp)

| Операция | Непосредственно в Dart MCP | Когда применять CLI или другой инструмент |
| --- | --- | --- |
| Диагностика | `analyze_files` с корнем проекта и по желанию списком путей. По умолчанию без автофиксов | `flutter analyze --fatal-infos` как одинаковый локальный и CI gate |
| Символы и API | `lsp` для hover, signature help и поиска workspace symbols, `read_package_uris` и `rip_grep_packages` для исходников зависимостей | `rg` по рабочему дереву. Для миграций сверять версии документации и исходников |
| Поиск и установка пакетов | `pub_dev_search`, `pub` | `flutter pub outdated`, явный review изменений pubspec и lockfile, сканирование OSV |
| Запуск, остановка, устройства | `launch_app`, `stop_app`, `list_devices`, `list_running_apps` включаются через `--enable=flutter_app_lifecycle`. Управляют запущенными сервером процессами | Flutter CLI для flavors, диагностики Gradle и сборки. Android CLI или Emulator CLI для управления AVD |
| Логи и ошибки | `get_runtime_errors` после DTD, `get_app_logs` для запуска через MCP при включённом lifecycle | `adb logcat` для ОС, native crash, permissions и фоновых процессов. Для чистого интервала сохранять отметку времени или фильтр PID |
| Hot reload / restart | `hot_reload` и `hot_restart` после подключения через `dtd` к debug приложению | `r` / `R` в интерактивном `flutter run`. Kotlin/Gradle/manifest требуют полной пересборки. Для проверки старта повторить cold launch |
| Widget tree и layout | `widget_inspector` → `get_widget_tree` / `get_selected_widget`. Driver даёт `get_diagnostics_tree` при подключённом расширении | DevTools Inspector для дерева и свойств рендера. Android layout получает дерево доступности ОС с другим охватом |
| Скриншот и ввод | `flutter_driver_command` поддерживает `screenshot`, tap, scroll и ожидания. Для захвата используйте отдельный debug entrypoint с Flutter Driver extension. Отображение изображения зависит от MCP-клиента | ADB или Android CLI для кадра устройства, клавиатуры, permissions и system UI. Maestro для повторяемых действий |
| DevTools и профилирование | `dtd` и `vm_service` дают программный доступ к debug/runtime данным. Можно вызвать нужные доступные VM service methods | Открыть ссылку DevTools из `flutter run` / IDE. Для jank, CPU, memory и размеров использовать соответствующие страницы, profile build и трассы |
| Тесты и формат | `run_tests` доступен с явным `--enable=run_tests`. `dart_format` и `dart_fix` также выключены по умолчанию | `flutter test`, `flutter test integration_test -d …`, `dart format` для exit code и одинакового прогона в CI |

Для live-ветки сначала запустите `flutter run -d <id> --print-dtd` или debug run в IDE. В Codex вызовите `dtd` с `listDtdUris`, затем `connect` и `listConnectedApps`. Укажите URI именно нужного приложения при нескольких сессиях. Ссылка DTD/VM Service — доступ к отладочной сессии. Храните её локально и исключите из общих логов. Проверка `widget_inspector` применима к обычному debug run. Для Flutter Driver заведите отдельный тестовый entrypoint, который вызывает `enableFlutterDriverExtension()` до запуска приложения и зависит от `flutter_driver` из SDK. [Настройка драйвера в skill](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-add-integration-test/SKILL.md) · [DTD и tools](https://github.com/dart-lang/ai/blob/dart_mcp_server-v1.2.2/pkgs/dart_mcp_server/README.md)

### Подключение к Codex на Windows

Откройте терминал в Flutter-проекте и проверьте `Get-Command flutter,dart,adb`. При необходимости добавьте в PATH каталоги `bin` Flutter SDK и `platform-tools` Android SDK. Затем выполните `flutter doctor -v`, `dart --version` и `dart mcp-server --help`. В Windows для STDIO можно указать полный путь к `dart.exe` и корню Flutter. Выберите ручную настройку или официальный плагин из §3, чтобы избежать двух экземпляров сервера. [Конфигурация Codex](https://learn.chatgpt.com/docs/extend/mcp)

~~~powershell
$flutterBin = Split-Path -Parent (Get-Command flutter).Source
$flutterRoot = Split-Path -Parent $flutterBin
$dartExe = Join-Path $flutterRoot 'bin\cache\dart-sdk\bin\dart.exe'
& $dartExe mcp-server --version
codex mcp add dart -- $dartExe mcp-server "--flutter-sdk=$flutterRoot"
codex mcp list
~~~

Укажите свои пути к SDK. Эквивалент для `%USERPROFILE%\.codex\config.toml`, либо доверенного проекта `.codex/config.toml`. Пример включает расширенный набор. Для базового оставьте два первых аргумента запуска. Запускайте из корня Flutter-проекта.

~~~toml
[mcp_servers.dart]
command = 'C:\path\to\flutter\bin\cache\dart-sdk\bin\dart.exe'
args = ['mcp-server', '--flutter-sdk=C:/path/to/flutter', '--enable=flutter_app_lifecycle,run_tests']
startup_timeout_sec = 60
tool_timeout_sec = 180
~~~

1. Откройте новую локальную сессию Codex. Проверьте `/mcp` в TUI. `codex mcp list` проверяет запись конфигурации.
2. Дайте запрос «Вызови Dart MCP analyze_files для корня текущего проекта без автофиксов. Верни список диагностик и имя инструмента». При отсутствии tool проверьте разрешённый root, STDIO startup и Flutter SDK. Сравните с `flutter analyze`.
3. Запустите debug-приложение, попросите вызвать DTD, вернуть часть widget tree и прочитать runtime errors. Внесите обратимую правку текста, вызовите hot reload и проверьте новый кадр.
4. Для проверки расширенной конфигурации используйте `list_devices` и `run_tests`. Успех привязывайте к конкретному устройству, файлу и наблюдаемому результату. Если запускаете приложение через MCP, используйте `stop_app` для PID этой сессии.

### Альтернативы и дополнения

| Интеграция | Возможности и ограничения | Установка, зрелость, стоимость |
| --- | --- | --- |
| [Mobile MCP](https://github.com/mobile-next/mobile-mcp/blob/main/README.md) | Android через ADB, screenshot, OS accessibility, taps/gestures, launch/stop. MCP передаёт изображение клиенту. Flutter-дерево и Dart diagnostics остаются в Dart MCP. Проверить доступность Semantics, выбор устройства и координаты на downscaled PNG | Док., [1.0.16](https://github.com/mobile-next/mobile-mcp/releases/tag/1.0.16) от 02.11.2026, Apache-2.0, в changelog есть исправление Windows PNG. Для пилота официальный `npx @mobilenext/mobile-mcp@latest install` с выбором клиента, для повторения закрепить пакет и runtime Node. Облачные устройства по условиям сервиса. [Changelog](https://github.com/mobile-next/mobile-mcp/blob/main/CHANGELOG.md) |
| [Marionette](https://github.com/leancodepl/marionette_mcp) | Flutter debug binding, взаимодействия с виджетами, скриншоты, логи, hot reload. Для app-level взаимодействия с Flutter. Нужны явная интеграция с приложением и VM Service. System UI проверять отдельно | Док. и пример автора, [v0.6.0](https://github.com/leancodepl/marionette_mcp/releases/tag/v0.6.0), HEAD 28.10.2026, Apache-2.0. Upstream показывает `flutter pub add marionette_flutter` и `dart pub global activate marionette_mcp`. В Windows отдельный smoke launcher, изображения и debug binding. Только эксперимент с отдельным debug entrypoint. |
| [Developer Knowledge MCP](https://developers.google.com/knowledge/mcp) | Поиск по официальной документации Google. Облачный read-only MCP с включением API и ключом Google Cloud, квоты по правилам сервиса | Optional. Для локального Android-справочника сначала оценить `android docs`. Для точного API плагина читать исходники установленной версии. |
| [Figma MCP](https://developers.figma.com/docs/figma-mcp-server/) | Узлы, переменные, изображения и assets. Предоставляет design context для агента | Optional, §6. |

**Граница ответственности.** Для проверки commit используйте CLI и тесты с exit code. Для разбирательства внутри живого Flutter-процесса используйте MCP. Для всего, что пользователь видит на устройстве, используйте кадр Android. Для одного эмулятора и фиксированного маршрута PowerShell-скрипт с ADB проще второго MCP. Mobile MCP полезен, когда агент регулярно исследует произвольные состояния, ему нужны изображения и структурированные действия прямо в чате.

## 5. Автоматическая визуальная разработка

### Три слоя наблюдения

| Слой | Что получает агент | Что подготовить |
| --- | --- | --- |
| Действительное устройство | Кадр ADB/Android CLI, дерево ОС, логи, taps/swipes, системные окна и клавиатура | AVD, serial, разрешение, density, locale, font scale, навигация, известные данные и состояние. Снять после подтверждения нужного состояния |
| Flutter runtime | Дерево виджетов, диагностика constraints, ошибки, горячий цикл | Debug run и DTD. Для Driver/Marionette дополнительно настроить debug entrypoint |
| Повторяемые проверки | Widget test и golden для изолированного состояния, integration_test или Maestro для маршрута | Фикстуры, шрифты, семантические идентификаторы, ожидания по событию и устойчивый runner |

Android Studio Emulator удобен для ручной разведки. Для скрипта возьмите готовый AVD из `emulator -list-avds`, запустите его через Device Manager либо `emulator -avd <имя>`, проверьте `adb devices -l` и `adb -s <serial> shell getprop sys.boot_completed`. Указывайте устройство в каждой команде. ADB предоставляет экран, логи и управление. UI Automator предоставляет Android accessibility/инструментацию, а `uiautomator dump` полезен для разведки. `adb shell input tap` годится для разового шага. В постоянном тесте используйте Semantics или Flutter finders, поскольку координаты меняются с viewport и системными inset. [Emulator CLI](https://developer.android.com/studio/run/emulator-commandline) · [ADB](https://developer.android.com/tools/adb) · [UI Automator](https://developer.android.com/training/testing/other-components/ui-automator)

**PowerShell smoke для скриншота.** Перед выполнением приложение уже открыто на тестовом экране. Вариант через временный файл на эмуляторе работает без зависимости от перенаправления бинарных stdout в разных версиях PowerShell.

~~~powershell
adb devices -l
$serial = Read-Host 'Введите serial тестового устройства'
$artifacts = New-Item -ItemType Directory -Force '.artifacts'
$remotePng = '/data/local/tmp/sc-ui-' + [guid]::NewGuid().ToString('N') + '.png'
$localPng = Join-Path $artifacts.FullName 'queue-light.png'
adb -s $serial shell screencap -p $remotePng
if ($LASTEXITCODE -ne 0) { throw 'screencap failed' }
try {
    adb -s $serial pull $remotePng $localPng
    if ($LASTEXITCODE -ne 0) { throw 'adb pull failed' }
} finally {
    adb -s $serial shell rm $remotePng | Out-Null
}
~~~

Для агента путь к PNG является указателем на артефакт. Просите явно открыть изображение доступным в сессии просмотрщиком. В Codex CLI можно передать его при старте команды. Сначала проверяйте, что получена нужная версия приложения, а после оценки оставляйте список конкретных исправлений. [Codex CLI options](https://learn.chatgpt.com/docs/cli/reference) · [Non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode)

~~~powershell
codex exec --sandbox read-only -i .artifacts/queue-light.png -- 'Оцени кадр экрана очереди по DESIGN.md. Укажи видимые дефекты, место и предлагаемые изменения. Оценку поведения привяжи к имеющимся результатам тестов.'
~~~

**Android CLI.** В Windows выполните `winget install --id Google.AndroidCLI` либо скачайте installer из официального раздела Download и запустите его после просмотра. Затем откройте новый терминал. Для устройств и команд используйте `android --help`, `android screen capture --help`, `android layout --help`. После запуска Flutter-приложения на одном тестовом устройстве проверьте `android screen capture -o queue.png` и `android layout`. При нескольких устройствах задайте ID по справке соответствующей команды. Официальный plugin добавляет навыки для обнаружения команд. Для Flutter оставьте `flutter build` и `flutter run` владельцами Flutter-сборки. [Download](https://developer.android.com/tools/agents/android-cli/download) · [Screen capture](https://developer.android.com/tools/agents/android-cli/commands/screen_capture) · [Layout](https://developer.android.com/tools/agents/android-cli/commands/layout)

~~~powershell
codex plugin marketplace add android/android-cli-plugin
codex plugin add android-cli@android-cli-plugin
~~~

### Подготовка и контроль итерации

1. **Воспроизводимый вход.** Обычный пользовательский маршрут или debug-only сценарий с фиксированными данными. Проверяйте назначение и идентификатор экрана через дерево/тест. Привязывайте ожидание к доступности элемента, окончанию загрузки или появлению нужного состояния.
2. **Первый кадр.** Снимите компактный экран, проблемное состояние и один эталон из текущего приложения. Фиксируйте SDK, device ID, viewport, locale, theme, text scale, сценарий, commit или хеш diff. Для репортов артефактов используйте синтетические данные.
3. **Оценка.** Визуально проверить обрезку, порядок чтения, первичное действие, отступы, состояние ошибки, safe areas и клавиатуру. Подтвердить часть наблюдений widget tests и Semantics, например доступность действия и отсутствие layout exceptions. Обосновать замечания конкретным участком кадра.
4. **Изменение.** Исправить конкретную проблему, выполнить hot reload для чистого Dart/layout изменения, повторить тот же маршрут. После изменений инициализации и регистрации плагинов провести полный запуск. Проверить обычный старт после отладки.
5. **Выход.** Diff, before/after кадры, результаты тестов, оставшиеся замечания, сведения об устройстве. Ограничить автоматический цикл двумя-тремя итерациями и поднять вопрос при конфликте критериев, нестабильном входе или неопределённом дизайне.

**Опубликованные демонстрации.**

- **Flutter, официальный материал.** Авторы показывают использование Dart MCP для диагностики приложения и горячей итерации. Это демонстрация слоя SDK/runtime. [Dart MCP in action](https://flutter.dev/blog/supercharge-your-dart-flutter-development-experience-with-the-dart-mcp-server)
- **Google, Android Studio Agent Mode.** Авторы показывают многошаговую реализацию в IDE, приводят пример задачи с исходным скриншотом и описывают сборку и исправление ошибок. Для работы с кадрами эмулятора см. также официальные материалы по Android CLI. Перенос на Flutter ограничен доступными командами сборки и семантикой экрана. [Agentic AI demo](https://android-developers.googleblog.com/2025/06/agentic-ai-takes-gemini-in-android-studio-to-next-level.html) · [Agent Mode tools](https://developer.android.com/studio/gemini/agent-mode)
- **Flutter, community.** Marionette показывает управление запущенным Flutter-приложением. `design-polish` от Chunky Tofu задаёт референс, визуальный проход, правку и повторную проверку с evaluator. Это реализация отдельных операций и опубликованный рецепт соответственно. Полный независимый эталон прогона Windows + Codex + Flutter с повторяемой оценкой качества в проверенных материалах не найден. [Marionette](https://github.com/leancodepl/marionette_mcp) · [Design-polish](https://github.com/ChunkyTofuStudios/flutter-skills/blob/main/skills/design-polish/SKILL.md)
- **Android Journeys.** Доступны из Android Studio и Android CLI по документации. Агент использует зрение для действий и утверждений. Studio Labs preview, для конфигурации проекта проверяйте требование AGP 9.0+, есть путь для предустановленного APK. Подходит для разведки, результаты зависят от интерпретации шага и состояния устройства. [Journeys](https://developer.android.com/studio/gemini/journeys)



## 6. Проектирование UI с агентом

В SmartCompressor переносим [согласованный HTML-прототип](../../docs/03-Screens.md#от-прототипа-к-нативному-экрану) напрямую в тему и виджеты Flutter. Для нового визуального направления создаём отдельный прототип со своими значениями токенов. Применение `better-design` закреплено в [правилах проекта](../../../AGENTS.md).

| Подход | Код, автоматизация и сопровождение | Затраты и зависимость |
| --- | --- | --- |
| Codex пишет Flutter UI по заданию или скриншоту | Самый быстрый вход для одного экрана. При заданной структуре, примерах и проверках агент пишет обычный Dart. Свободный текст повышает разброс визуальных решений | Существующая подписка. Сохраняется обычный repo и SDK. [Flutter Material](https://docs.flutter.dev/ui/design/material) |
| Codex, навыки и дизайн-система проекта | Рекомендуемый основной путь. Агент сначала читает тему, живой образец и повторно используемые компоненты. Самостоятельно строит варианты состояний. Widget tests и screenshots показывают расхождения | Затраты на первый экран и поддержку небольшого набора компонентов. Токены и компоненты принадлежат проекту. [Flutter adaptive](https://docs.flutter.dev/ui/adaptive-responsive) · [Навык по адаптивности](https://github.com/flutter/agent-plugins/blob/main/skills/flutter-build-responsive-layout/SKILL.md) |
| Figma → Codex → Flutter | Подходит при готовом UI kit или работе с дизайнером. Выбрать небольшой frame, получить `get_design_context`, скрин и переменные, вручную сопоставить с ColorScheme/TextTheme/компонентами. Проверить constraints, RTL, text scale, semantics и реальные данные в Flutter | Figma seat/квоты плюс подписка Codex. Плагин и доступ зависят от workspace. Перенос можно делать по экспортированным PNG и таблице токенов при отсутствии MCP. [Figma tools](https://developers.figma.com/docs/figma-mcp-server/tools-and-prompts/) · [Доступ](https://developers.figma.com/docs/figma-mcp-server/rate-limits-access/) |
| FlutterFlow Studio → экспорт | Можно собрать прототип, экспортировать Flutter и оценить diff. У официального Codex plugin есть typed workspace, изменения в ветке, валидация и отдельный экспорт. При продолжающихся правках в Studio источником истины остаётся Studio. Для handoff зафиксировать экспорт, собрать его с чистого checkout и отдельно оценить навигацию, state, theme, зависимости и повторный экспорт | План с code download и нужными функциями, отдельная авторизация Studio. Код остаётся доступным при экспорте, продолжающийся round-trip создаёт зависимость от генератора и модели проекта. [Codex plugin](https://docs.flutterflow.io/flutterflow-cli/codex/) · [Тарифы](https://www.flutterflow.io/pricing) |

Для CLI способ подключения Figma из документации — `codex mcp add figma --url https://mcp.figma.com/mcp`, затем авторизация в браузере. В desktop используйте официальный плагин из каталога, если он доступен в аккаунте. Проверьте чтение одного frame по ссылке до включения в процесс. [Figma remote setup](https://developers.figma.com/docs/figma-mcp-server/remote-server-installation/)

Для работы без Figma заведите один референсный экран, `DESIGN.md`, `ThemeData` с `ColorScheme` и `TextTheme`, плюс несколько компонентов после появления реального повторения. В задании укажите иерархию и состояния, подтвердите 1–2 кадра, переведите подтверждённые размеры и роли в тему. Для Figma-токенов ведите mapping «роль → Dart API → тест», например semantic surface → `ColorScheme.surface` и contrast checks в обеих темах. Для новых компонентов вначале достаточно `@Preview` или widget harness. Previewer запускает Flutter в веб-среде, проверку Android plugins и viewport выполняйте на устройстве. [Material](https://docs.flutter.dev/ui/design/material) · [Widget Previewer](https://docs.flutter.dev/tools/widget-previewer) · [Flutter accessibility](https://docs.flutter.dev/ui/accessibility)

## 7. Тестирование и quality gates

| Инструмент | Проверяет | Удобство Codex и слепые зоны |
| --- | --- | --- |
| `dart format`, `flutter analyze`, `flutter_lints` | Форматирование, типы, ошибки/предупреждения, правила вроде async context и Future usage при подходящих lint | Простые CLI gates. Не доказывают корректность поведения, разрешений или layout. [Анализатор](https://dart.dev/tools/analysis) · [Lints](https://pub.dev/packages/flutter_lints) |
| `flutter test` | Unit-логика и widget tests, действия, ошибки, state transitions и размер/семантика виджета | Быстрый повтор из Codex. Каналы платформы обычно требуют fake или эмулятор. Инициализация, process death и OEM поведение отдельно. [Flutter testing](https://docs.flutter.dev/testing/overview) |
| `matchesGoldenFile` | Пиксельный эталон для конкретного кадра и среды | Используйте закреплённые SDK, ОС CI, шрифты, DPR, размер, locale и время. Небольшой набор эталонов и ручное подтверждение обновления. Не проверяет навигацию, состояние вне кадра и корректность самого эталона. [Flutter API](https://api.flutter.dev/flutter/flutter_test/matchesGoldenFile.html) |
| Flutter a11y guidelines | Android touch targets, labels и отдельные проверки contrast, плюс собственные assertions semantics | Легко добавить в widget suite. Проверяйте TalkBack и focus на устройстве, особенно сложные жесты, модальные окна и порядок чтения. [AccessibilityGuideline](https://api.flutter.dev/flutter/flutter_test/AccessibilityGuideline-class.html) |
| `integration_test` | Полный маршрут Flutter с WidgetTester на Android, реальный runtime и plugins | `flutter test integration_test -d <serial>` из корня. Удобны in-app finders. Системные окна и другая app UI требуют внешнего драйвера. [Flutter integration](https://docs.flutter.dev/testing/integration-tests) |
| [Maestro](https://docs.maestro.dev/maestro-cli/how-to-install-maestro-cli) | Установленный APK, black-box переходы, system UI, скриншоты и сценарий через YAML | Windows ZIP + Java 17+, используйте launcher из bin и `maestro --version`. На Flutter найдёт Semantics identifier или текст, Dart Key внутренний. Нестабильную анимацию и исключения проверяйте логами и событиями. [Flutter selectors](https://docs.maestro.dev/get-started/supported-platform/flutter) |
| [Patrol](https://patrol.leancode.co/documentation) | Flutter finders плюс нативная автоматизация разрешений и системных действий. Полезен при сложном гибридном сценарии с контролем из Dart | 4.11.0, Apache-2.0, штатные `dart pub global activate patrol_cli`, `patrol doctor`, `patrol test`. Цель Android поддержана, Windows desktop как цель не поддерживается. Полный host smoke на Windows здесь не проводился. [Platforms](https://patrol.leancode.co/documentation/supported-platforms) · [Release](https://github.com/leancodepl/patrol/releases/tag/patrol-v4.11.0) |
| [OSV-Scanner](https://google.github.io/osv-scanner/usage/) | Известные CVE/OSV по разрешённым пакетам, Gradle lockfiles при их наличии | В 2.7.0 поддерживаются `pubspec.lock` и `.dart_tool/package_config.json`. Для app CI передайте lockfile. При выборе package_config выполните `flutter pub get` и укажите скрытый путь явно. Сверить обнаруженный список пакетов. Лицензии, supply-chain trust и неизвестные уязвимости требуют отдельного review. [Manifest support 2.7.0](https://github.com/google/osv-scanner/blob/v2.7.0/docs/supported_languages_and_lockfiles.md) |
| [DevTools](https://docs.flutter.dev/tools/devtools/performance) | Inspector, frame timings, CPU, memory и leaks через сравнение снапшотов, app size с соответствующим артефактом | Для производительности профиль на физическом устройстве и повторяемый вход. Debug эмулятор полезен для поиска причины. Автоматические пороги вводить после измерения стабильности на сопоставимом железе. |

**Минимальные gates.** Всегда формат, analyze, затронутые unit/widget и полный быстрый suite перед PR. UI change добавляет тест состояния, семантику, кадры и route smoke. Native change добавляет Android debug build, реальное устройство для permissions/lifecycle, логи. Dependency change добавляет review lockfile, лицензий и сканирование известных advisories. Release change добавляет подписанный build, проверку артефакта и internal-track smoke. Для кода агента проверяйте отмену асинхронной операции, disposal, mounted после await, double-tap, пустые/длинные данные, поведение старого состояния и ошибки IO. Уменьшайте пространство для ошибки тестами поведения и явными контрактами.

Ручной фокус для SmartCompressor после появления продукта — выбор файлов/доступ по URI, исчерпание места, отказ кодека, выгрузка процесса во время длительной операции, поведение на реальном устройстве и сохранение оригиналов. Связанные решения должны исходить из [требований проекта](../../docs/00-Start.md).


## 8. Повторяемый workflow и toolkit

### От задачи до выпуска

| Этап | Вход | Исполнитель и действие | Выход и проверка | Участие владельца |
| --- | --- | --- | --- | --- |
| Specification | Запрос, ограничения, пользовательский маршрут | Владелец и Codex фиксируют observable acceptance criteria и тестовые данные | Карточка с позитивным и отказным сценарием, проверкой каждого критерия | Утвердить продуктовые решения и спорные случаи |
| Planning | Карточка, AGENTS.md, дизайн, текущий код | Codex находит точки входа, аналог, зависимости и риск, выбирает проверку | Небольшой список файлов и тестов, объяснение риска и границ | Проверить изменение архитектуры, данных и публичного API |
| Implementation | План и образцы | Codex правит слой UI, состояние и тесты в одной ветке | Локальный diff, тестируемые состояния, без дрейфа зависимостей | По необходимости согласовать новый SDK или зависимость |
| Static Analysis | Исходники и lockfile | CLI запускает format, analyze и быстрые тесты | Exit codes и вывод диагностики | Автоматически |
| Build | Зафиксированный toolchain и вариант | Flutter CLI собирает debug APK, печатает причину ошибки | Артефакт из нужного коммита/рабочего дерева | Автоматически |
| Emulator | APK, AVD, фикстуры и serial | Flutter run или ADB, Maestro либо integration_test достигает состояния | Подтверждены package, route, fixture и окно | Один раз подготовить AVD и данные |
| Visual Inspection | Кадр и рубрика | Codex читает изображение, сравнивает с референсом, проверяет ошибку и переснимает | Before/after, замечания, версия устройства и открытые вопросы | Утвердить новый визуальный эталон |
| Automated Tests | Исправленный diff | CLI повторяет быстрый suite и изменившиеся device tests | Exit codes, тестовый лог, при падении кадр и воспроизведение | На реальном устройстве пройти рискованные сценарии |
| Review | Diff, критерии и артефакты | Codex review либо независимый reviewer проверяет контракт, ошибки и неподтверждённые claims | Список находок с местом, фиксы и повтор затронутых проверок | Принять решение по UX, данным, permissions и риску |
| Commit | Проверенный diff | Git фиксирует только относящиеся к задаче файлы | Коммит и чистый ожидаемый diff относительно базы | Commit/push по согласованному режиму работы |
| CI | PR или commit SHA | GitHub Actions воспроизводит gates с чистого checkout | Статусы PR, артефакт и логи с версией SDK | Разобрать блокирующие расхождения среды |
| Release | Утверждённый commit, versionCode, notes, signing | Владелец или доверенный release job строит/загружает AAB во внутренний трек | Подпись, хеш, результат тестирования Play install, решение о rollout | Подпись и доступы, store claims, production rollout |

**Один агент по умолчанию.** В одном сеансе проще держать связь между критериями, правками и кадрами. Для высокорискового изменения используйте второй read-only review с исходными критериями, diff и артефактами. Кандидаты на параллельную работу — отдельная реализация fixture, независимый тест маршрута или аудит прав доступа. Цена второго агента — передача контекста, отдельный diff и интеграция. Измеряйте эффект на своих задачах по найденным дефектам, времени до зелёного CI и повторным правкам. [Codex review commands](https://learn.chatgpt.com/docs/developer-commands) · [Worktrees](https://learn.chatgpt.com/docs/environments/git-worktrees)

Один writer на область кода и один владелец интеграции. Создавайте worktree из известной базы, назначайте ветку и отдельный serial/AVD или время на общий эмулятор. Общий ADB и эмулятор не изолируются Git. Сначала просмотрите оба diff и изменения lockfile, объедините выбранные коммиты, затем повторите gates на объединённом HEAD. Для маленьких задач хватит карточки и короткого плана. Формальный spec-driven workflow имеет смысл для миграций, сквозных контрактов и нескольких участников. [Git worktree](https://git-scm.com/docs/git-worktree) · [GitHub Spec Kit](https://github.github.com/spec-kit/reference/agentic-sdd.html)

### Как сделать из этого набор навыков

Пример раскладки для версионируемого toolkit и проектов. Храните upstream SHA и лицензию для вендоренных процедур. Обновляйте пакет выборочно после одного smoke на контрольном проекте.

~~~text
ai-toolkit/
  skills/flutter-screen-verify/SKILL.md
  templates/AGENTS.md
  templates/task.md
  templates/flutter-android-ci.yml
  scripts/verify-flutter.ps1
  mcp/codex-dart.toml.example
  docs/versions.md

flutter-project/
  AGENTS.md
  DESIGN.md
  .agents/skills/flutter-screen-verify/SKILL.md
  .github/workflows/android-ci.yml
  tool/verify-flutter.ps1
  test/
  integration_test/
  .maestro/                    # при внешнем smoke
  .artifacts/                  # gitignored
~~~

Глобально держите `%USERPROFILE%\.agents\skills` для лично используемых независимых процедур, `%USERPROFILE%\.codex\AGENTS.md` для нескольких общих предпочтений и Codex MCP config для путей данной машины. В проекте фиксируйте выбранные навыки, версию Flutter, зависимости и app lockfile, команды, fixture entrypoints, CI, правила и критерии приёмки. Изменение общей инструкции для всех проектов проверяйте на втором проекте до распространения. Пути и секреты рабочих машин храните локально. [Agent skills locations](https://learn.chatgpt.com/docs/build-skills) · [AGENTS.md scope](https://learn.chatgpt.com/docs/agent-configuration/agents-md)

**Пример AGENTS.md для Flutter-проекта.**

~~~markdown
# Flutter Android

- Перед правкой UI прочитай DESIGN.md и аналогичный экран. Переиспользуй
  тему и компоненты. Изменения общей темы обоснуй отдельно.
- Данные и Android IO остаются за границами UI. Для тестов используй
  fixture и существующую точку внедрения зависимостей.
- Из корня выполни powershell -NoProfile -File tool/verify-flutter.ps1.
- Для нового маршрута добавь integration_test или расширь действующий.
  Передай serial явно. Кадры и логи сохраняй в .artifacts/.
- В отчёте укажи проверенные критерии, команды, exit codes, serial и
  непроверенные сценарии. Эталоны меняй после review визуального diff.
- Подписанные артефакты собираются в выделенном release-процессе.
~~~

**Пример собственного `.agents/skills/flutter-screen-verify/SKILL.md`.**

~~~markdown
---
name: flutter-screen-verify
description: Implement and verify a Flutter Android screen using the project theme, reproducible fixtures, widget tests, and emulator screenshots.
---

# Проверка экрана Flutter

1. Прочитай критерии задачи, AGENTS.md, DESIGN.md, ближайший экран и его тесты.
   Укажи маршрут, состояние данных и существующие компоненты для переиспользования.
2. Реализуй минимальный сценарий. Добавь widget test на действие и отказ.
   Убедись, что длинный текст и увеличенный шрифт сохраняют доступ к действию.
3. Выполни gate проекта. Открой сценарий на явно выбранном AVD.
   Снимай кадр после проверки видимого маркера нужного состояния.
4. Открой PNG. Проверь заголовок, основное действие, ошибки, clipping, safe areas
   и тему. Укажи область и критерий для каждого замечания.
5. Исправь подтверждённые дефекты, повтори сценарий с теми же параметрами.
   При конфликте визуальных критериев оставь кадр и запроси решение владельца.
6. Верни diff, кадры, команды и результаты. При недоступном устройстве
   зафиксируй проверку Android как не выполненную и приложи результаты локальных тестов.
~~~

**Автоматический gate `tool/verify-flutter.ps1`.** Пример для app repo с коммитнутым `pubspec.lock`, каталогами `lib` и `test`. Для generated Dart сначала отдельно определите, кто и как обновляет generated files, и согласуйте охват format gate. В PowerShell проверяйте exit code каждой нативной команды. [Pub get](https://dart.dev/tools/pub/cmd/pub-get) · [dart format](https://dart.dev/tools/dart-format)

~~~powershell
$ErrorActionPreference = 'Stop'

flutter pub get --enforce-lockfile
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

dart format --output=none --set-exit-if-changed lib test
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

flutter analyze --fatal-infos
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

flutter test
exit $LASTEXITCODE
~~~

### Пример задачи «Очередь сжатия»

Учебный сценарий для будущего проекта. Данные подставляет fixture с тремя файлами, один из которых вернул ошибку. Действие «Повторить» меняет только состояние элемента, без обработки реальных файлов. Согласованный дизайн-референс — ближайший существующий список приложения. Значения viewport и критерии в примере иллюстративны.

| Критерий приёмки | Как доказать |
| --- | --- |
| При пустой очереди видны объяснение и основное действие «Добавить файлы» | Widget test с пустой fixture, проверка доступности CTA и кадр |
| Элемент с ошибкой показывает имя и действие «Повторить». Нажатие вызывает ровно один retry, во время запроса CTA недоступен | Widget test с управляемым Future и fake, assertions на ID и количество вызовов |
| После повторного отказа видна ошибка и retry снова доступен. Back возвращает на исходный экран | Widget test на повторный отказ и device test на маршрут через обычную навигацию |
| Длинное имя, ширина 360 dp и text scale 1.5 не прячут статус и CTA. Обе темы сохраняют читаемую иерархию | Widget matrix с фиксированными размерами, `tester.takeException()` и проверкой видимости/fit. Кадры light/dark на AVD, review по рубрике |
| Кнопки имеют доступные имена и target 48×48 dp | Widget semantics и `meetsGuideline`; TalkBack при изменении паттерна навигации |
| Fixture доступна только через тестовый entrypoint. Обычный запуск использует штатные данные | Проверка diff и smoke обычного старта отдельно от fixture |

1. Дайте Codex карточку, путь к образцу и поручите вызвать `$flutter-screen-verify`. Первым результатом должен стать план привязки критериев к существующим компонентам и точкам тестирования.
2. Codex добавляет состояние и виджет, использует стандартные темы и существующую маршрутизацию. Сначала гоняет `flutter test test/queue_screen_test.dart`, потом общий gate. Имена файлов в примере предполагают соответствующие добавленные тесты.
3. Codex запускает `flutter test integration_test/queue_flow_test.dart -d <serial>`. Для скриншота запускает debug fixture отдельно, подтверждает на экране ошибочный элемент, снимает PNG через §5. Для UI исследования можно применить MCP widget tree и hot reload. Для регулярного black-box smoke закрепляет Semantics identifier и запускает `maestro test .maestro/queue.yaml` на подготовленном AVD.
4. Codex открывает PNG. Если длинный путь при 1.5× вытесняет действие, переносит действие в область, доступную при узкой ширине, повторяет кадры и layout assertions. Агент прикладывает оба кадра и diff, затем проводит обычный cold launch. Владелец подтверждает эталон и затем принимает PR.

Пример `.maestro/queue.yaml` для установленного тестового APK с package ID `dev.example.compressor`, уже подготовленными данными и тестовыми идентификаторами. Идентификаторы задаются через `Semantics(identifier: 'queue.open', …)` и соответствующие виджеты. Избегайте `clearState` на рабочем устройстве. [Maestro Flutter](https://docs.maestro.dev/get-started/supported-platform/flutter) · [Maestro selectors](https://docs.maestro.dev/reference/selectors/core-selectors)

~~~yaml
appId: dev.example.compressor
---
- launchApp
- tapOn:
    id: "queue.open"
- assertVisible:
    id: "queue.retry"
- takeScreenshot: queue-error
~~~

### Шаблон карточки

~~~markdown
# Результат
Кто открывает экран, что делает и какой результат видит.

## Контекст
Маршрут, референс, тема, компоненты, существующее состояние и fixture.

## Приёмка
- AC1. Когда ..., видно ... . Проверка: widget test ...
- AC2. Если ..., после действия ... . Проверка: device flow ...
- AC3. На ширине ... с text scale ... . Доказательство: PNG и assertion ...

## Границы
Что разрешено менять, какие состояния и платформы включены.

## Артефакты
Diff, команды и exit codes, параметры устройства, кадры before/after.
~~~

Путь Kotlin/Compose остаётся отдельным направлением для сравнительного прототипа. Там роль Flutter CLI выполняют Gradle-задачи модуля, а UI проверяют Compose previews и instrumentation. Проверяйте реальные имена задач и variant. [Нативные инструменты и библиотеки](02-Libraries-and-starter.md) · [Android Compose samples](https://github.com/android/compose-samples)

## 9. Coding agents и стоимость

Оценка по доступным поверхностям на дату проверки. Размер поддерживаемого репозитория зависит от поиска, контекста, модели и постановки задачи. Все рассматриваемые редакторы/CLI могут работать с несколькими файлами и запускать локальные проверки при подходящих разрешениях. Прямое управление Flutter идёт через SDK, MCP или тесты. Различия — интеграция с IDE/устройством, поддерживаемые skills, способ входа и биллинг.

| Агент | Возможности для Flutter на Windows | Оплата и добавочная ценность |
| --- | --- | --- |
| **OpenAI Codex** | Локальные app/CLI, terminal, MCP, Agent Skills, AGENTS.md, изображения и Git worktrees. Для Android через ADB или Android CLI, для Flutter runtime через Dart MCP | Основной выбор. Вход с ChatGPT использует права и лимиты плана. API key расходует отдельный OpenAI API budget. CI качества можно сделать полностью детерминированным. [Auth](https://learn.chatgpt.com/docs/auth) · [CLI](https://learn.chatgpt.com/docs/cli/reference) · [Changelog](https://learn.chatgpt.com/docs/changelog) |
| **Claude Code** | [2.1.318](https://github.com/anthropics/claude-code/releases/tag/v2.1.318) от 04.11.2026. Windows через поддерживаемый native setup или WSL по документации. MCP, skills и официальный Flutter plugin. Emulator через shell/MCP, изображения передаются поддерживаемым клиентом. Хорош для независимого review и локальных инструкций | Доступ по подходящим планам Claude, например Pro от $20/мес. при помесячной оплате в США и Max от $100/мес., либо Anthropic Console/API по отдельному биллингу. Имеет смысл при измеримом улучшении review. [Setup](https://code.claude.com/docs/en/setup) · [Skills](https://code.claude.com/docs/en/skills) · [Costs](https://code.claude.com/docs/en/costs) · [Тарифы Claude](https://claude.com/pricing) |
| **Cursor** | Windows IDE, кодовая индексация, редактор и agent terminal, MCP и skills. Есть официальный Dart & Flutter marketplace plugin. Android screenshots через локальный CLI/устройство и поддерживаемый input | Отдельный тариф Cursor, Pro от $20/мес. по опубликованному прайсу, лимиты и usage по его правилам. Добавочная ценность — редактор и интегрированный workflow, если они удобнее текущей IDE. [Skills](https://cursor.com/docs/skills) · [Pricing](https://cursor.com/pricing) · [Changelog](https://cursor.com/changelog) |
| **Gemini in Android Studio** | Agent Mode с Android tooling и несколькими файлами, IDE-интеграция сборки и устройства, MCP и skills по документации. Особенно полезен на Android boundary, Gradle и Kotlin. Journeys отдельная preview-функция. Compose-specific preview относится к Compose | Есть отдельные consumer/business tiers и BYOK. Актуальные условия зависят от аккаунта и региона. Дополнение для Android диагностики и пилота Journeys. [Agent Mode](https://developer.android.com/studio/gemini/agent-mode) · [Tiers](https://developer.android.com/studio/gemini/feature-comparison) |
| **Gemini CLI** | Репозиторий активен, [v0.67.0](https://github.com/google-gemini/gemini-cli/releases/tag/v0.67.0) от 04.11.2026. CLI, MCP и shell могут обслуживать Flutter проект, проверяйте auth текущей редакции | С 18.06.2026 прекращён consumer-вход Login with Google для Gemini CLI и старых IDE-расширений Code Assist. В документации v0.67.0 остаются Gemini API key, Vertex AI и поддерживаемые лицензии, включая Enterprise. Проверьте квоты и биллинг выбранного способа. Для новой потребительской настройки Google предлагает Antigravity. [Статус consumer](https://developers.google.com/gemini-code-assist/docs/deprecations/code-assist-individuals) · [Auth CLI](https://github.com/google-gemini/gemini-cli/blob/v0.67.0/docs/get-started/authentication.mdx) |
| **Google Antigravity CLI/IDE** | Поддержка Windows у CLI, официальный Flutter plugin и Android CLI, в IDE есть специальная интеграция Android и Flutter accessibility agent | Отдельный Google entitlement и лимиты. Осмысленный эксперимент при потребности в IDE Device Hub или accessibility audit. [CLI](https://antigravity.google/docs/cli/install) · [Планы](https://www.antigravity.google/docs/plans) · [Flutter tools](https://docs.flutter.dev/ai/tools) |
| **OpenCode** | MIT, stable [v1.19.5](https://github.com/anomalyco/opencode/releases/tag/v1.19.5) от 28.10.2026 по GitHub latest. Windows CLI, shell, MCP и .agents/skills. Доступность изображений зависит от клиента и провайдера модели | Клиент свободный, провайдер отдельный. Документация OpenCode описывает ChatGPT OAuth для поддерживаемых планов, это нужно проверять в фактической версии клиента и аккаунте. API keys оплачиваются по правилам провайдера. Полезен для смены поставщика или отдельного review. [Install](https://opencode.ai/docs/) · [Skills](https://opencode.ai/docs/skills) · [Providers](https://opencode.ai/docs/providers/) |

Разделяйте интерактивную подписку и headless automation. На своей машине можно запускать авторизованный Codex CLI и `codex exec`. Для hosted CI используйте обычные инструменты сборки и тестов. Если позже добавите агентский review в CI, используйте поддерживаемый для этой среды способ аутентификации, выделенный бюджет и минимальные права. [Codex non-interactive](https://learn.chatgpt.com/docs/non-interactive-mode) · [Codex auth](https://learn.chatgpt.com/docs/auth)


## 10. CI/CD и выпуск

| Где | Действия | Права и результат |
| --- | --- | --- |
| Рабочая станция | Анализ и тесты, `flutter build apk --debug`, ADB, локальный DevTools, анализ Gradle errors, черновик release notes по diff | Обычная работа без production credentials. Debug APK, тестовые логи и кадры |
| GitHub Actions PR | Чистый checkout, закреплённый SDK/JDK, pub get по lockfile, анализ, тесты, debug build и артефакт | Read-only token и отдельный runner. Device tests идут отдельным job с подготовленным AVD/KVM или контролируемым runner |
| Доверенная сборка | `flutter build appbundle --release`, signed AAB, хеш, при необходимости symbols и mapping, release notes | Protected branch/tag, upload key и пароли в отдельной защищённой среде, права доступа только к нужной задаче |
| Play Console | Проверить listing, permissions, Data safety, versionCode, target API, загрузить AAB, установить из internal track и пройти smoke | Владелец управляет аккаунтом и production rollout. Используйте Play App Signing и отдельный upload key. [Android signing](https://developer.android.com/studio/publish/app-signing) |
| Автозагрузка в Play | Fastlane `supply` / `upload_to_play_store` либо Codemagic publishing, вначале internal track | Play Developer API и service account с минимальными разрешениями. Первоначальная настройка в Play Console вручную. Подтверждение production promotion отдельно. [Fastlane](https://docs.fastlane.tools/actions/supply/) · [Codemagic](https://docs.codemagic.io/yaml-publishing/google-play/) |

**Пример PR workflow.** Вариант для обычного Flutter app с Android target и коммитнутым lockfile. Перед первым использованием сопоставьте Java и Android SDK с Gradle Wrapper/AGP проекта. Git refs действий сверены через `git ls-remote` и закреплены полными SHA. Workflow ниже предназначен для проверки PR. [Secure use](https://docs.github.com/en/actions/reference/security/secure-use) · [Checkout](https://github.com/actions/checkout) · [Setup Java](https://github.com/actions/setup-java) · [Flutter action](https://github.com/subosito/flutter-action/tree/1a449444c387b1966244ae4d4f8c696479add0b2) · [Upload artifact](https://github.com/actions/upload-artifact)

~~~yaml
name: Android PR
on:
  pull_request:
  workflow_dispatch:

permissions:
  contents: read

jobs:
  verify:
    runs-on: ubuntu-24.04
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
        with:
          persist-credentials: false
      - uses: actions/setup-java@b843ebf9b913146b38da2eaa7aeddf76074ae1ad # v6
        with:
          distribution: temurin
          java-version: '21'
      - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
        with:
          channel: stable
          flutter-version: '3.47.9'
      - run: flutter --version
      - run: flutter pub get --enforce-lockfile
      - run: dart format --output=none --set-exit-if-changed lib test
      - run: flutter analyze --fatal-infos
      - run: flutter test
      - run: flutter build apk --debug
      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7
        with:
          name: android-debug-apk
          path: build/app/outputs/flutter-apk/app-debug.apk
          if-no-files-found: error
~~~

При расширении CI добавляйте матрицу устройств после одного стабильного Android smoke. Для OSV-Scanner V2 после `pub get` запустите `osv-scanner scan source -L pubspec.lock`. Проверьте, что сканер вывел ожидаемые пакеты. Для Gradle включайте проверку поддерживаемых resolved lockfiles, когда проект их использует. Обновления зависимостей проходят отдельный PR с анализом API, лицензии и тестом изменённой границы. [OSV usage](https://google.github.io/osv-scanner/usage/) · [Supported manifests](https://google.github.io/osv-scanner/supported-languages-and-lockfiles/)

**Защита выпуска.** Храните upload keystore и credentials в отдельном контуре, ограничивайте доступ и резервируйте ключ. Исключите keystore, `key.properties` и service-account JSON из репозитория, скриншотов, контекста агента и общих артефактов. На release runner создавайте временные файлы, подавляйте вывод секретов, удаляйте файлы после работы и проверяйте сертификат подписи. Привяжите выпуск к утверждённому SHA и уникальному versionCode. PR из недоверенной ветки не получает подпись и Play access. Для GitHub Environment проверьте доступность required reviewers на своём тарифе и visibility. При отсутствии функции используйте отдельный ручной выпуск. [Environments](https://docs.github.com/en/actions/concepts/workflows-and-actions/deployment-environments) · [Actions billing](https://docs.github.com/en/actions/concepts/billing-and-usage)

**Релизная проверка.** На 05.11.2026 официальная страница Play требует для новых и обновляемых обычных Android-приложений target API 36+. Перед отправкой перепроверьте требования своего типа приложения, учётной записи, версию политики, доступ к production и данные в Play Console. APK удобно устанавливать локально. AAB предназначен для дистрибуции, установку из него подтвердите через внутренний трек или `bundletool`. Flutter `--split-debug-info` и символы сохраняются для выпуска с обфускацией по его настройкам. [Target API](https://developer.android.com/google/play/requirements/target-sdk) · [Условия тестирования для personal accounts](https://support.google.com/googleplay/android-developer/answer/14151465) · [bundletool](https://developer.android.com/tools/bundletool) · [Flutter release](https://docs.flutter.dev/deployment/android)

**Когда платить за дополнительный CI.** GitHub Actions удобно использовать при GitHub как источнике истины. Fastlane [2.241.2](https://github.com/fastlane/fastlane/releases/tag/2.241.2), MIT, активен по состоянию на 05.11.2026. Даёт повторяемые metadata и upload, требует поддерживать Ruby/Bundler, runner и доступы. Codemagic упрощает Flutter CI и signing, расходует отдельные минуты и хранит интеграции у сервиса. Его тарифы и возможности runner сверяйте перед подключением. [Fastlane setup](https://docs.fastlane.tools/getting-started/android/setup/) · [Codemagic Android signing](https://docs.codemagic.io/yaml-code-signing/signing-android/) · [Codemagic pricing](https://codemagic.io/pricing/)

## 11. Рекомендуемый стек

| Уровень | Состав | Результат |
| --- | --- | --- |
| **Minimal** | Codex локально с ChatGPT sign-in, Flutter stable + Android SDK, ADB/AVD, компактный AGENTS.md, выбранные официальные skills по layout и тестам, `flutter analyze` + `flutter test`, визуальная приёмка кадра с помощью Codex | Экран, тест и APK воспроизводятся на одном устройстве. Дополнительные подписки и API для этого уровня не требуются |
| **Recommended** | Minimal + Dart MCP для runtime, свой screen verify skill, единая тема и fixture, integration_test, GitHub Actions PR, OSV, небольшой набор goldens и smoke на реальном устройстве. Android CLI при регулярной диагностике, Maestro при внешних Android сценариях | Замкнутый цикл разработки и проверок, доказательства по PR, воспроизводимый выпуск через Play internal. Один основной device test tool на сценарий |
| **Experimental** | Mobile MCP для свободной разведки UI, Marionette для app-specific debug interactions, Journeys для ad hoc проверки, Figma MCP при готовом дизайне, FlutterFlow для ограниченного export spike, Antigravity для IDE/доступности | Пилоты на копии учебного проекта с конкретным критерием экономии или нового покрытия |

## 12. Пошаговое внедрение

Оценки — ориентиры для разработчика с уже установленным Windows/Android SDK. Время первого Gradle bootstrap, загрузок SDK и настройки аккаунтов учитывается отдельно.

| Приоритет | Настройка и эффект | Усилия | Проверка | Зависит от |
| --- | --- | --- | --- | --- |
| 1 | Проверить PATH, `flutter doctor -v`, отдельный AVD, `adb devices -l`, создать учебный Flutter app. [Установка Flutter Android](https://docs.flutter.dev/platform-integration/android/setup) | 30–90 мин | Debug APK открывается, PNG сохранён и просмотрен | SDK и образ устройства |
| 2 | Добавить AGENTS.md, карточку, gate и три навыка layout/widget/unit. [Flutter AI](https://docs.flutter.dev/ai/get-started) · [Skill format](https://agentskills.io/specification) | 45–90 мин | Codex называет навыки, валидный diff проходит gate, сознательно внесённый lint останавливает gate | 1 |
| 3 | Подключить Dart MCP, проверить analyzer и DTD. [MCP](https://learn.chatgpt.com/docs/extend/mcp) · [Dart tools](https://github.com/dart-lang/ai/blob/dart_mcp_server-v1.2.2/pkgs/dart_mcp_server/README.md) | 30–90 мин | `/mcp`, анализ реального корня, widget tree, правка и reload с кадром | 1–2 |
| 4 | Сделать один экран по §8, fixture и visual review. Сохранить один integration_test. [Device tests](https://docs.flutter.dev/testing/integration-tests) | 2–4 ч помимо реализации экрана | Повтор с чистого запуска, одинаковая fixture, позитивный и отказный тест, before/after | 1–3 |
| 5 | Добавить PR gates и проверку resolved deps. [GitHub Actions](https://docs.github.com/en/actions) · [OSV](https://google.github.io/osv-scanner/usage/) | 1–3 ч | Чистый checkout строится, проверочный failing PR красный, APK скачивается | 2–4 |
| 6 | Пройти реальное устройство и Play internal release, зафиксировать ключ/версию/чек-лист. [Flutter release](https://docs.flutter.dev/deployment/android) · [Play upload](https://developer.android.com/studio/publish/upload-bundle) | 2–4 ч настройки плюс Play processing | Установка из внутреннего трека, SHA и versionCode сверены, сценарий проходит в release | 4–5 и доступы владельца |
| 7 | Выделить устойчивый toolkit и проверить перенос на второй независимый app. [Codex skills](https://learn.chatgpt.com/docs/build-skills) | 1–3 ч после первого проекта | Новый проект проходит базовые gates с заменой только локальных путей/ID и критериев | 1–6 |
| По сигналу | Android CLI/Maestro для UI вне Flutter, Figma MCP при дизайн-источнике или Fastlane для повторяющихся релизов. [Android CLI](https://developer.android.com/tools/agents/android-cli) · [Maestro](https://docs.maestro.dev/get-started/supported-platform/flutter) · [Figma](https://developers.figma.com/docs/figma-mcp-server/) · [Fastlane](https://docs.fastlane.tools/actions/supply/) | 1–3 ч на отдельный пилот | Измерить, какой ранее ручной шаг исчез или какой сценарий теперь проверяется | Свой воспроизводимый маршрут |

## 13. Пробелы и собственные решения

| Пробел | Достаточно небольшого скрипта или skill | Когда нужен самостоятельный инструмент |
| --- | --- | --- |
| Экран с нужной fixture, device readiness и PNG | PowerShell выбирает serial, проверяет boot, запускает маршрут тестом, снимает PNG и пишет JSON с параметрами и exit codes. Используйте синтетические данные | При пуле устройств потребуется очередь, эксклюзивная аренда AVD, сброс, контроль процессов и сбор артефактов при сбоях |
| Проверка семантики и рендера | Widget/Golden harness фиксирует темы, DPR, шрифт и viewport, Maestro проверяет видимый маршрут, Codex открывает PNG и даёт замечания по рубрике | Если нужен автоматический vision gate на множестве проектов, потребуется калибровочный набор размеченных дефектов, оценка ложных срабатываний и политика решения конфликтов |
| Единый доступ к app runtime и Android OS | Dart MCP для DTD, ADB/Android CLI для экранов ОС, один проектный skill с порядком вызовов | Собственный MCP оправдан, когда нужно унифицировать выдачу изображений, ограничения действий и маршрутизацию по нескольким устройствам. Сначала стабилизировать CLI и формат результатов |
| Background lifecycle, permissions, миграции и real-device behavior | Чек-лист по конкретному контракту, device test и пара физически разных устройств. Для миграций использовать тестовую базу предыдущей версии, для фоновой работы фиксировать ограничения Android и восстановление после прерывания | Для широкой матрицы OEM, производительности и длительных задач понадобится регулярный стенд, контроль температуры, battery state, версий ОС и состояние установки |
| Эволюция навыков между агентами | Фиксировать SHA, версию SDK и smoke на одном контрольном проекте. Отделять инструкции от скриптов, .agents/skills от адаптеров отдельных клиентов | Распространяемый плагин и централизованный реестр полезны после появления нескольких пользователей и повторяющихся обновлений |

Минимальный собственный контур — `fixture → route assertion → device capture → visual review → report`. Контракт скрипта принимает serial, сценарий и каталог артефактов. Возвращает PNG, структурированный результат с идентификатором сборки, лог и ненулевой exit code при невыполненном маршруте или захвате. Отдельно записывайте результат автоматических assertions и замечания visual review. Это позволяет повторять процесс и менять агент или MCP с теми же критериями приёмки.

## 14. Первоисточники

Ссылки на `SKILL.md`, команды и ограничения приведены рядом с соответствующими утверждениями. Основные точки для повторной сверки:

- Flutter и Dart — [официальные AI integrations](https://docs.flutter.dev/ai/get-started), [Flutter toolchain](https://docs.flutter.dev/reference/flutter-cli), [Dart MCP 1.2.2](https://github.com/dart-lang/ai/releases/tag/dart_mcp_server-v1.2.2), [архив SDK](https://docs.flutter.dev/release/archive), [архитектура](https://docs.flutter.dev/app-architecture/guide).
- Codex — [skills](https://learn.chatgpt.com/docs/build-skills), [AGENTS.md](https://learn.chatgpt.com/docs/agent-configuration/agents-md), [MCP](https://learn.chatgpt.com/docs/extend/mcp), [CLI](https://learn.chatgpt.com/docs/cli/reference), [authentication](https://learn.chatgpt.com/docs/auth).
- Android — [ADB](https://developer.android.com/tools/adb), [Android CLI](https://developer.android.com/tools/agents/android-cli), [Android CLI release notes](https://developer.android.com/tools/agents/android-cli/release-notes), [Play signing](https://developer.android.com/studio/publish/app-signing), [Play target API](https://developer.android.com/google/play/requirements/target-sdk).
- Тесты и дизайн — [Flutter testing](https://docs.flutter.dev/testing/overview), [DevTools](https://docs.flutter.dev/tools/devtools), [Maestro Flutter](https://docs.maestro.dev/get-started/supported-platform/flutter), [Patrol](https://patrol.leancode.co/documentation), [Figma MCP](https://developers.figma.com/docs/figma-mcp-server/).
- CI и зависимости — [GitHub Actions security](https://docs.github.com/en/actions/reference/security/secure-use), [OSV-Scanner](https://google.github.io/osv-scanner/usage/), [Flutter Android release](https://docs.flutter.dev/deployment/android).
