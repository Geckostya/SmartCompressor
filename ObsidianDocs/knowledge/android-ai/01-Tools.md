# Инструменты и настройка среды

[Карта базы](README.md) · Инструкции по Flutter сверены 2026-11-05.

## Flutter для Windows и Android

Для SmartCompressor используйте существующую папку `app` и версию Flutter из CI. Команды запуска и локальные пути есть в [README приложения](../../../app/README.md). Команда `flutter create` ниже предназначена для нового учебного проекта.

1. Установить Flutter SDK на стабильном канале и добавить его `bin` в `PATH`. Для работы в Android Studio подключить плагин Flutter. [Установка Flutter](https://docs.flutter.dev/install), [плагин для Android Studio](https://docs.flutter.dev/tools/android-studio).
2. В Android Studio завершить настройку SDK и подготовить эмулятор или подключить телефон. Если диагностика указывает на непринятые лицензии SDK, выполнить `flutter doctor --android-licenses` и прочитать условия. [Настройка Android](https://docs.flutter.dev/platform-integration/android/setup).
3. Для сборки под Windows установить Visual Studio с набором **Desktop development with C++**. [Настройка Windows](https://docs.flutter.dev/platform-integration/windows/setup).
4. Выполнить `flutter doctor -v` и `flutter devices`. Для пробного запуска нужны исправная цепочка сборки Windows, рабочий Android SDK и доступное Android-устройство.

Из папки для учебных проектов создать пробное приложение и запустить его на Windows. Затем завершить текущий запуск клавишей `q` и повторить команду `flutter run -d ID_УСТРОЙСТВА`, подставив идентификатор телефона или эмулятора из `flutter devices`.

```powershell
flutter create --platforms=windows,android flutter_probe
Set-Location flutter_probe
flutter analyze
flutter test
flutter run -d windows
```

Записать версию Flutter, результат запуска и возникшие сложности. При дальнейшей работе проверять, что тот же пользовательский сценарий выполняется на обеих платформах. [Справочник Flutter CLI](https://docs.flutter.dev/reference/flutter-cli).

## Справочник по нативному Android

### Базовые инструменты Android

| Инструмент | Для чего | Как начать |
| --- | --- | --- |
| Android Studio, стабильный канал | Редактор, сборка, отладка, Preview, Logcat и профилирование | Завершить Setup Wizard; не переходить на Canary ради одной ИИ-функции |
| Android SDK | Компиляторная платформа и инструменты Android | В SDK Manager установить платформу для выбранного проекта, Build-Tools, Platform-Tools; Command-line Tools — для работы из терминала/CI |
| Android Emulator и один AVD | Быстрая проверка обычного интерфейса | Создать телефон в Device Manager; дополнительные образы добавлять под матрицу тестов |
| Настоящий Android-телефон и USB-кабель | Разрешения, фон, кодеки, память, нагрев и поведение производителя | Включить USB debugging и подтвердить подключение своего ПК |
| Git | История, откат и сравнение изменений ИИ | Проверить `git --version`; если отсутствует — [Git for Windows](https://git-scm.com/install/windows) |
| Один ИИ-агент | Реализация, объяснение ошибок, рефакторинг и проверки | Начать с уже доступного агента; Gemini в Studio оценить на небольшой задаче |

Порядок установки описан в [официальном руководстве Studio](https://developer.android.com/studio/install). AVD создаётся через [Device Manager](https://developer.android.com/studio/run/managing-avds). Для телефона есть [инструкция подключения](https://developer.android.com/studio/run/device); перед выпуском нужна проверка на реальном устройстве.

Отдельная установка Java часто не нужна: со Studio поставляется JBR — JDK от JetBrains. Важно согласовать JDK, которым Gradle запускается в IDE, терминале и CI. Современные проекты могут фиксировать его через Gradle Daemon JVM criteria. Не выбирать случайную Java только по номеру «новее»: совместимость зависит от AGP/Gradle. [JDK в Android-сборках](https://developer.android.com/build/jdks).

Gradle запускать через **wrapper проекта** (`gradlew.bat`), отдельный глобальный Gradle для этого не требуется. [Сборка из командной строки](https://developer.android.com/build/building-cmdline).

### Как распределить работу между ИИ и IDE

Предлагаемая схема: один агент отвечает за текущие изменения, Studio используется для сборки, отладки и просмотра результата. Если хотите сравнить агентов, выдайте им одну и ту же маленькую задачу в отдельных копиях проекта и сравните работающий результат и затраты.

**Gemini Agent Mode** полезен там, где важна интеграция с Android: документация описывает сборку, установку на подключённое устройство, скриншоты, Logcat и действия через ADB. Доступность зависит от установленной версии и аккаунта. [Agent Mode](https://developer.android.com/studio/gemini/agent-mode).

**Codex** удобно использовать для работы по репозиторию с переиспользуемыми инструкциями. Навык — папка с `SKILL.md` и при необходимости шаблонами/скриптами. Текущая документация указывает `.agents/skills` для навыков проекта. [OpenAI Docs: навыки](https://learn.chatgpt.com/docs/build-skills). Наличие навыка не добавляет доступ к телефону: инструмент проверки должен быть настроен отдельно.

### Дополнительные инструменты

- **Официальные Android skills:** [android/skills](https://github.com/android/skills). Подключать под задачу, например анализ R8, миграции и настройку тестов; сначала прочитать содержимое и зафиксировать используемую ревизию. Набор ориентирован на специализированные случаи, где модели ошибаются. Он не заменяет стартовый проект.
- **Maestro:** для повторяемых пользовательских сценариев. Сейчас документация поддерживает нативную установку на Windows и рекомендует WSL лишь при необходимости; требуется Java 17+. Сначала проверить один сценарий локально. [Установка](https://docs.maestro.dev/maestro-cli/how-to-install-maestro-cli).
- **CI:** после первой работающей локальной сборки. Сервер должен повторять команды проекта; для Android потребуется настроенный SDK. [Пример Gradle в GitHub Actions](https://docs.github.com/en/actions/tutorials/build-and-test-code/java-with-gradle).
- **NDK/CMake:** только при компиляции собственного C/C++ или соответствующей зависимости. Для обычного Compose-интерфейса не нужны. [Назначение и установка NDK](https://developer.android.com/studio/projects/install-ndk).
- **Figma/Stitch:** когда нужно согласование макетов или несколько вариантов дизайна; подробности в [дизайн-процессе](04-Design.md).

### Проверка нативного Android-проекта

Ниже команды для **будущего созданного Android-проекта**. В текущей папке SmartCompressor пока документация, wrapper отсутствует. Здесь эти команды не запускались.

```powershell
git --version
.\gradlew.bat --version
.\gradlew.bat tasks
.\gradlew.bat :app:assembleDebug
```

Для обычного модуля `app` ожидается debug APK без ошибок сборки. При другом имени модуля/вариантах брать задачи из `tasks`. Затем запустить приложение через Run и проверить, что подключённое устройство определяется. `adb` входит в SDK Platform-Tools; если его нет в PATH, вызывать по фактическому пути SDK. [ADB](https://developer.android.com/tools/adb).

Среда готова к первой задаче, когда одна и та же сборка проходит из Studio и терминала, приложение открывается на устройстве, видны его логи и удаётся внести небольшое изменение без пересоздания проекта.
