# HEVC телефона, HDR и независимая проверка 4K

Продолжение draft PR #1 после `9c1a373e8d457ab2072a4c8e5ec2562681362e73`. Физический телефон не использовался. Опубликованный APK `0a04cec` не содержит этих изменений и не заменяется этой работой.

## Причина отказа и область поддержки

Прежний `MediaValidation.video` принимал только AVC/AAC: HEVC попадал в общий отказ «неподдерживаемая дорожка». Со скриншота пользователя известны MP4, hvc1, mp4a, 1920×1080, 28 секунд, 86.1 MB. Профиль, HDR, цвет и состав всех дорожек неизвестны; оригинал не получен. Успешная обработка именно пользовательского файла пока не подтверждена.

Android теперь принимает AVC/HEVC и AAC/MP3 mono/stereo. HEVC требует подтверждённых SPS параметров SDR 8-бит 4:2:0, BT.709/BT.601 и диапазона. Отказ сообщает кодек, причину, число физических/распознанных дорожек и техническую сводку без GPS, путей и codec-specific data. Счётчик физических `trak` не даёт Android MediaExtractor незаметно пропустить субтитры/метадорожки. Он читает заголовки потоково, поддерживает extended 64-bit и size=0; повреждённые длины и повторный moov отклоняются.

Выход остаётся H.264/AAC. HEVC→H.264 и потери MP3→AAC показаны перед запуском. Дополнительные видео/звук, субтитры, HDR/BT.2020, 10-бит и неизвестный HEVC цвет не отбрасываются/не преобразуются молча. Значения MP4-метаданных не гарантируются: предупреждение сохранено. Геометрия, поворот, реальные кадры, аудиоканалы/частота/тайминг и цвет проверяются прежним строгим сравнением. Неправильный HEVC/MP3 результат не проходит как готовая H.264/AAC копия. Исходники не удаляются.

Windows worker пока принимает AVC/AAC: сервер объявляет input capabilities; Android проверяет их до передачи. Legacy capabilities трактуются как AVC/AAC. Это граница платформ, а не обещание всех контейнеров и кодеков.

## Почему KEEP_HDR недостаточно

Закреплён Media3 **1.4.1**. KEEP_HDR допускает fallback с tone mapping. Здесь HDR отклоняется по платформенным тегам и HEVC SPS до преобразования. Дополнительно реальный decoder format и `requestSdrToneMapping` проходят `SdrInputPolicy`; запрос преобразования или HDR параметры завершаются отказом. Listener отменяет любой fallback с HDR mode, отличным от KEEP_HDR. Непроверенный результат удаляется, исходник сохраняется. Режим согласия на HDR→SDR не добавлен. [Официальные сценарии и fallback](https://developer.android.com/media/media3/transformer/supported-formats), [API именно 1.4.1](https://github.com/androidx/media/tree/1.4.1/libraries/transformer).

## 4K: конфигурация не равна кодированию

SCResources: Android API29 google_apis x86_64, 4 ГБ RAM, software GPU. Standalone Java probes используют MediaCodec+EGL+MediaMuxer без приложения/Media3. AVC encoder `OMX.google.h264.encoder` объявляет width16..1920, height16..1088; 3840×1714/2160 size/rate unsupported, но configure/start принимают обе конфигурации.

| Реальные Surface кадры | Передано / закодировано | EOS | Итог |
|---|---:|---|---|
|1280×720|5 / 5|да|успех|
|3840×1714|1 / 0|нет|IllegalStateException|
|3840×2160|1 / 0|нет|IllegalStateException|

Native log: `SoftAVCEnc: Fill memory records failed = 0x191`, `Failed to initialize encoder`, OMX `0x80001001`. Значение внутреннего 0x191 не установлено; это не доказательство нехватки всей RAM. Фактическое независимое кодирование подтверждает предел AVD; capability check приложения не обходится. Это не вывод о 4K на физическом телефоне. [Android VideoCapabilities](https://developer.android.com/reference/android/media/MediaCodecInfo.VideoCapabilities). Код probes и JSON находятся рядом с отчётом.

## CI Kotlin

[Run43504375636](https://github.com/Geckostya/SmartCompressor/actions/runs/43504375636), exact `9c1a373`: первая Android job132158063839 завершилась при разрешении Kotlin2.2.21 stdlib, plugin BOM/API из plugins.gradle.org для Flutter SDK included build `:gradle`, до компиляции приложения. Это не версия Kotlin самого app. Исходный runner не сохранил HTTP/debug данные, поэтому первопричина fetch неизвестна. Позднее тот же POM вернул HTTP200 через Plugin Portal/Maven Central; это не доказывает причину прежнего отказа.

Повтор того же коммита без правок успешен: Android build132213629632, Android native132213632080, Windows132213633073. Версии SDK/Kotlin не менялись. [Изоляция included builds](https://docs.gradle.org/current/userguide/composite_builds.html), [Plugin Portal и зависимости](https://plugins.gradle.org/docs/mirroring).

## Корпус и лицензии

Собственные lavfi testsrc/sine fixtures: hvc1, hev1, DisplayMatrix90°, 1080p90 кадров, 10-бит SDR, HLG/BT.2020, subtitle track, неподтверждённый VUI, AAC/MP3. Это короткие синтетические ролики, не телефонный оригинал и не замена [прежних реальных длительных/6.74ГБ испытаний и памяти](../ResourcesReview/README.md).

`app/tool/generate-codec-fixtures.ps1 -FfmpegBin <FFmpeg9/bin> -OutputDirectory <отдельная папка>` создаёт файлы и manifest/probe. Перед обновлением тестовых видео проверяйте raw HEVC VUI и DisplayMatrix. Компактные синтетические MP4 лежат в `app/integration_test/support/video/`; их размещает на эмуляторе `app/tool/stage-android-video.py`. Случаи hev1/rotation/1080p включаются через SC_CODEC_REVIEW и app-папку sccodecs.

Исследованы [Minimo MIT](https://github.com/minimo-pro/minimo_video), [light_compressor_v2 MIT](https://pub.dev/packages/light_compressor_v2/license). MediaCodec/MediaMuxer сами по себе не гарантируют сохранения HDR/звука. Их код не копировался. Runtime зависимостей/FFmpeg плагинов не добавлено. FFmpeg/x264/x265 используются только как внешние инструменты тестовых данных; GPL-компоненты не включены в приложение. [FFmpeg licensing](https://ffmpeg.org/legal.html).

## Проверки

198 unit/widget, анализатор, 7 проектных JVM и 12 Android HEVC/MP3 сценариев прошли. Общий Gradle task первоначально зацепил три сторонних Flutter integration_test screenshot JVM-теста с несовместимым Mockito/JDK; новый CI task ограничен `:app:testDebugUnitTest`. Ошибка стороннего harness не выдаётся за продуктовую регрессию или полный успех всех Gradle-модулей.

Полная native-регрессия прошла: Android API29 **76 passed/12 platform skips**, Windows **13 passed/75 platform skips**. Review HEVC дополнительно включает hev1, поворот и 1080p90 реальных кадров (в обычном CI эти три более затратных случая явно пропущены). Source SHA проверяется после каждого положительного/отрицательного сценария; несовместимые результаты отклонены до публикации. Неподтверждённые форматы не объявляются поддержанными ради зелёных тестов.

Независимый ffprobe с полным декодированием подтвердил шесть H.264/AAC копий: по30 кадров для hvc1/hev1/MP3/H.264+MP3/rotate90 и90 для1920×1080; stereo48кГц и BT.709 сохранены. [Полные probes и SHA](verified-output-probes.json), [SHA входов](fixture-hashes.json). Rotate90 сохраняет DisplayMatrix90°; сравнение всех30 авторотированных кадров даёт SSIM0.933585. Это дополнительная проверка ориентации, не критерий без потерь или обещание визуального качества всех сцен.

Реальный файл6738678009байт из прежних испытаний дополнительно прочитан новым **скомпилированным app-парсером**:2 физических дорожки,12.0682мс без чтения payload/копирования/перекодирования. [Результат](large-mp4-parser.json), TrackCountProbe.java. Это проверка64-bit box arithmetic на настоящем большом файле, не повтор полного кодирования4K и не новый замер памяти.

Native screen audit: **3 passed Android +3 Windows**,360×800/100%,320×568/200%,1280×800/200%. Новый HEVC/MP3 launch review включён в общую матрицу экранов/состояний; [репрезентативные PNG](screens/) просмотрены визуально. На320/200% содержание прокручивается, «Назад»/«Начать» доступны; конверсия/потери находятся в основном содержимом, не в раскрываемых подробностях. Отдельный widget-тест прокручивает до обоих предупреждений, проверяет геометрию и отмену. Широкая компоновка показывает их вместе. Использованы существующие Material/AstraQueue стили, крупные превью, порядок информации и история не менялись. TalkBack, OEM-кодеки, Android14 permissions и телефонный оригинал не проверены.

Генератор корпуса отдельно выполнен в новой папке успешно. Большие ресурсы/память в предыдущем отчёте относятся к прежним AVC/JPEG испытаниям; новый пик HEVC RAM отдельно не измерялся. Обычный main APK собирается отдельно от integration-test APK; прежний опубликованный0a релиз остаётся неизменным.
