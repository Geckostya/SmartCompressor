# Проверка очереди, выбора и настроек — 13 ноября 2026

Ветка draft PR #1: `codex/simple-navigation-proposal`, основа `3bf7d0f`. Изолированный checkout; исходный `C:/Projects/SmartCompressor` и установленное приложение на телефоне не изменялись. PR не объединялся, релиз не публиковался.

## Что перенесено из AstraQueue

Прочитаны пользовательский `DesignLab/AstraQueue/flutter-preview/README.md` и релевантный Flutter-код, просмотрены его Android/Windows-снимки. Применён better-design. Сохранены фон/зелёный акцент, крупное превью, адаптивная сетка и читаемые размеры. Иерархия карточки: превью → размер → тип → дата → имя, затем состояние и действия. Демо ETA, ожидаемая экономия и общий процент не выданы за реальные данные.

Настройки разделены на четыре группы: сжатие, сохранение/место, доступ Android, помощь/диагностика. Основные значения доступны сразу; вторичные объяснения раскрываются. Крупный текст сохраняет доступ к кнопкам; исправлены перенос «Компьютеры» и пересечение многострочного текста с округлой рамкой кнопки.

## Результаты

| Проверка | Результат и границы |
| --- | --- |
| `tool/verify-flutter.ps1` | Формат, analyze `--fatal-infos`, 191 unit/widget-тест прошли. |
| Windows `integration_test/acceptance_test.dart` | 13 passed, 62 платформенных skips. Проверены актуальные резерв и восстановление. |
| Android29 `acceptance_test.dart` | 65 passed, 9 skips, **1 failed**: локальное кодирование конфликтующих цветовых тегов вернуло `video_frame_loss`. Невалидный результат не опубликован. |
| Native UI review | Windows 5 passed; Android29 4 passed/1 Windows-only skip. 360×800/100%, 320×568/200%, 1280×800/100/200%; текст/прокрутка/выбор/нижние действия. |
| MediaStore catalog | 5 passed: native пагинация, сортировка, MIME-фильтр, опасные URI, выбор/отмена100/200%; JPEG fixtures и неподдерживаемый PNG. Отдельная проверка SHA-256 фактических байтов JPEG. |
| Windows 300 МиБ | Реальная loopback TLS-передача → native encode → download/SHA-256, проверка оригинала и ограниченной миниатюры прошли. Проверка preview отклоняет неверный hash и изменённые байты. |
| Android 300 МиБ | Staging и SHA-256 прошли; encode отклонён `video_frame_loss` на эмуляторе. Это **не подтверждённая поддержка больших видео Android**. |
| Обычный APK | `flutter build apk --debug --target lib/main.dart --target-platform android-arm64,android-x64` прошёл. APK сохранён отдельно от тестового build-output и проверен `apksigner verify`. На телефон не устанавливался. |
| PNG | 26 Android + 28 Windows native-render снимков проверены по сигнатуре/chunks/CRC. Это 54 синтетических layout-captures, не 54 проверки аппаратных кодеков. |

300-МиБ fixture — валидный 1-секундный AVC/30 кадров с большим MP4 `free` box и явными BT.709-тегами. Он проверяет byte paths и отсутствие прежнего размера256МиБ, но не доказывает обработку долгого/high-bitrate видео или4ГиБ. Отдельные конфликтующие color fixtures/проверки не ослаблялись. Несостоявшаяся попытка software fallback для frame loss в продукт не включена. Watchdog без muxer samples ограничен60секундами; проверки кадров, цвета, звука, размеров и длительности сохранены.

## Ограничения и точность истории

Выбор больше20 проверен для45 URI пакетами20/20/5 и системного fallback25, включая отсутствие усечения и позднюю отмену. Работа с историей после пересоздания LocalJobs/чтения журнала проверена тестом. Скрытие требует saved phase, уменьшенного сохранённого результата и повторного SHA-256 кандидата; source/result различаются, failed/unfinished/no-gain/legacy unknown остаются видимыми. Переключение фильтра не теряет выбор. Native hash дополнительно сравнивается с собственным JPEG и неверным digest; массовое URI-переиспользование/OEM-провайдеры не испытывались.

Предел MP4 поднят сквозным образом до4ГиБ. JPEG сохраняет256МиБ/25Мп; видео —10минут,4K/60fps и прежние ограничения кодеков. Потоковый IO не означает ограниченную память любого стороннего кодера. Проверена 64-bit арифметика3ГиБ; полный4ГиБ encode и измерение пикового RSS не выполнены. Для больших входов Windows нужна увеличенная квота; стандартная1ГиБ не повышалась автоматически. Старый спутник с maxBytes256МиБ честно отклоняет большой вход.

SHA совпадает с байтами в момент чтения, не блокирует MediaStore навечно. Проверки только среди исторических кандидатов загруженных страниц, по одной; cache лишь на поколение просмотра, сбрасывается на refresh/resume. Поздние изменения требуют обновления. Наличие старой копии для удаления оригинала проверяется отдельным действием.

## Снимки

Данные/названия синтетические; изображение получено из существующего AstraQueue reference. Android UI review использует fake catalog/журнал для воспроизводимости, но настоящий Android renderer. Настоящий MediaStore проверен отдельным native suite. Android-экраны на Windows — проверка общего Flutter layout; карточки спутника ниже — настоящий Windows-компонент с отдельным хранилищем и локальным JPEG. Физический телефон, TalkBack, OEM viewer, системный Android14 partial picker, холодный рестарт обычного APK и живой Android↔Windows LAN этой итерацией не проверены.

| Поверхность | Снимок |
| --- | --- |
| Android picker360/100% | [Файлы](picker-android-360-1x.png) |
| Android picker320/200%, подтверждён выбор1 | [Выбрано](picker-selected-android-320-2x.png) |
| Android очередь360/100% | [Карточки](queue-cards-android-360-1x.png) |
| Android очередь320/200%, нижние действия | [Просмотр и повтор](queue-bottom-android-320-2x.png) |
| Android настройки360/100% | [Основные группы](settings-android-360-1x.png) |
| Android настройки320/200%, нижние действия | [Диагностика](settings-bottom-android-320-2x.png) |
| Windows picker1280/100%, общий Flutter layout | [Сетка](picker-selected-windows-1280-1x.png) |
| Windows очередь1280/100%, общий Flutter layout | [Карточки](queue-cards-windows-1280-1x.png) |
| Windows настройки1280/200%, общий Flutter layout | [Сохранение](settings-storage-windows-1280-2x.png) |
| Настоящий Windows спутник1280/100% | [JPEG](companion-queue-windows-1280-1x.png) |
| Настоящий Windows спутник1280/200% | [Просмотр файла](companion-queue-windows-1280-2x.png) |

Отдельный reviewer проверил снимки по direction/reference. Конкретные найденные дефекты исправлены и пересняты. Финальный Android UI тест дополнительно ждёт relayout после ensureVisible и проверяет счётчик1: ранний capture до layout ошибочно показывал нулевой выбор. Скриншот сам по себе не заменяет assertion. Избыточность отдельных recovery-действий оставлена осознанно: публикация, диагностика, корзина оригинала и очистка рабочих файлов имеют разные последствия.

## Повторение

На Windows любые команды запускаются по `AGENTS.md` через `pythonw.exe tool/run-silent.pyw`, абсолютный executable, новый log-dir, конечный timeout и скрытый desktop. Ниже аргументы Flutter, не разрешение запускать команды на личном телефоне:

```text
test integration_test/acceptance_test.dart -d windows --reporter expanded
test --no-uninstall integration_test/acceptance_test.dart -d <disposable-emulator>
test --no-uninstall integration_test/media_catalog_test.dart -d <disposable-emulator> --dart-define=SC_CATALOG_EMULATOR=true --dart-define=SC_CATALOG_ACCESS=full --dart-define=SC_CATALOG_EXPECT_MEDIA=true
test integration_test/media_ui_review_test.dart -d windows --dart-define=SC_UI_REVIEW=true
test --no-uninstall integration_test/media_ui_review_test.dart -d <disposable-emulator> --dart-define=SC_UI_REVIEW=true
test integration_test/large_media_test.dart -d windows --dart-define=SC_LARGE_MEDIA=true
```

Catalog fixtures/grants создаются только disposable-emulator harness (`tool/verify-android-catalog.sh` в CI). После native UI нужны extraction и `tool/verify_png_evidence.py`; новый install может удалить Android code_cache со снимками. Production APK всегда собирается заново с target `lib/main.dart`, потому что integration suite пишет APK тестового runner в тот же build-output.

Standalone APK: `SmartCompressor-AstraQueue-review-2026-11-13.apk`,168856116байт, SHA-256 `af28550b78497493c3478a21ff51c26f46a414e907b713ef4f22d3a560ceb412`. Debug certificate SHA-256 `8254d3591e1cd4431b2f6e0f8a709a09c2ddd8be92a1f873f4344f5d4ef6302b`. Сборка использует существующий локальный debug keystore; совместимость с текущей установленной версией на телефоне этой итерацией не проверялась. При несовпадении подписи удаление приложения/данных не разрешено.
