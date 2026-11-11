# Проба Android-кодеров и состав переноса

[Исследование конкурентов](README.md) · [Аудит исходников](05-Code-reuse-and-licenses.md) · [Реестр решений](../../docs/09-Decisions-and-plan.md)

**6 ноября 2026 года.** Для локального Android-маршрута выбран нативный код `flutter_compress 2.0.1` под MIT. Он сохранил размеры 640×360, число кадров и ориентацию у проверенных MP4, а также обработал JPEG с EXIF и прозрачный PNG. Запрос размера в 1 МиБ дал 1 504 104 байта при пределе 1 048 576. У minimo берём сценарии проверок. Сравнительный прогон выполнен в отдельных APK. Состав последующей интеграции сверён с [текущим приложением](#что-уже-в-app).

## Что и как проверили

- **Среда.** Windows, Flutter 3.47.9, Dart 3.13.7, debug APK для Android API 37 x86_64, Medium Phone, Android Emulator 37.2.13.0, режим AVD read-only. Установленного физического Android-устройства в ADB не было. Сборки выполнялись в отдельных временных проектах.
- **Кандидаты.** Исходный Dart-адаптер `VideoCompressorAdapter` и его модели из minimo `d6b462662b50` с `light_compressor_v2 1.11.0`. В тестовом приложении для `AppSettingsService` задана заглушка префикса имени. Второй путь вызвал опубликованный пакет `flutter_compress 2.0.1`, Android-движок на Media3 1.4.1. Основные файлы Android-движка в пакете сверены с репозиторием `446659d305a9`. [Адаптер minimo](https://github.com/minimo-pro/minimo_video/blob/d6b462662b501e182d7dddef6583a207a0a50fa5/lib/features/compression/data/video_compressor_adapter.dart) · [Lockfile minimo](https://github.com/minimo-pro/minimo_video/blob/d6b462662b501e182d7dddef6583a207a0a50fa5/pubspec.lock) · [Версия пакета](https://pub.dev/packages/flutter_compress/versions/2.0.1).
- **Профиль видео.** H.264 MP4, запрошено 900 кбит/с, разрешение без явного уменьшения, звук при наличии. Штатный адаптер minimo запросил AAC 128 кбит/с, у `flutter_compress` параметр аудиобитрейта оставлен по умолчанию. На низкобитрейтном файле для диагностики выключили `keepOriginalIfLarger` у `flutter_compress`. У minimo оставили проверку полезности, зашитую в адаптер.
- **Проверка выхода.** Выгрузили результаты из приватного каталога через ADB и сверили их SHA-256 с устройством. На ПК полностью декодировали MP4 с остановкой на ошибке и посчитали кадры. У фото проверили пиксельные размеры, EXIF и диапазон альфа-канала. SHA-256 каждого из десяти входов до и после прогона совпал. Время в таблице измерено от вызова до результата на этом эмуляторе, в том числе с диагностическим копированием у minimo.

## Видео

| Вход | Исходный размер | minimo, байты и время | flutter_compress, байты и время |
| --- | ---: | --- | --- |
| `sc-fixture.mp4`, H.264 High, 1280×720, 240 кадров, AAC | 6 664 257 | 1 371 878 · 8,77 с. 240 кадров, 1280×720, AAC, 8,04 с | 1 987 590 · 5,29 с. 240 кадров, 1280×720, AAC, 8,02 с |
| `sc-baseline.mp4`, H.264 Baseline, 640×360, 150 кадров, AAC | 1 045 779 | 651 666 · 3,72 с. 150 кадров, **640×368**, AAC, 5,06 с | 554 413 · 1,84 с. 150 кадров, 640×360, AAC, 5,03 с |
| `sc-rotated.mp4`, тот же поток с матрицей +90° | 1 045 779 | 650 547 · 3,64 с. Портретные пиксели **368×640**, матрица поворота отсутствует | 553 573 · 1,81 с. 640×360 и матрица +90°, отображается как 360×640 |
| `sc-silent.mp4`, 640×360, 150 кадров, без звука | 997 912 | 571 111 · 2,29 с. 150 кадров, **640×368**, без аудиодорожки | 510 827 · 1,80 с. 150 кадров, 640×360, без аудиодорожки |
| `sc-low.mp4`, 320×180, видео около 113 кбит/с | 58 888 | Временный файл 452 302 байта. Адаптер удалил его и вернул пропуск | При отключённой проверке роста выдал 400 960 байт. На продуктовой стороне это «экономии нет» |
| `sc-invalid.mp4`, повреждённый | 21 | `UnsupportedVideoException`, без выхода | `VideoCompressException(compress_failed)`, без выхода |

На входе 720p одинаковый запрос 900 кбит/с дал около 1 236 кбит/с у minimo и 1 910 кбит/с у `flutter_compress`. В пробе `targetSizeMB: 1` у `flutter_compress` получен файл **1 504 104 байта при потолке 1 048 576**. Это превышение примерно на 43%. Для поля «до 1 МиБ» надо сравнивать фактический размер после записи. Размеры файлов в таблице не устанавливают относительное визуальное качество.

На `sc-long.mp4` отмену вызвали на первом ненулевом прогрессе. Минимальная наблюдаемая единица — один запуск. У minimo операция завершилась отменой через 11,49 с от старта, у `flutter_compress` через 1,11 с от старта. Это время всего сценария до ответа. Выходов отменённых задач в проверенных рабочих каталогах не оказалось. Повторный запуск `sc-baseline.mp4` после отмены завершился у обоих и дал те же размеры, что в первом проходе.

## Фото

| Вход и параметры | Результат flutter_compress |
| --- | --- |
| `sc-exif.jpg`, 1800×1200, 2 810 417 байт, EXIF Orientation 6, дата съёмки и тестовые GPS. JPEG quality 65, сторона до 1200, `keepExif: true` | **308 809 байт**, 800×1200, Orientation 1. Дата съёмки и GPS-теги сохранились |
| Тот же вход, `keepExif: false` | **308 491 байт**, 800×1200, Orientation отсутствует. Проверенные дата съёмки и GPS-теги удалены, поворот встроен в пиксели |
| `sc-alpha.png`, 960×640, 3 471 байт, диапазон альфа 0…99. Сторона до 600 | **1 730 байт**, 600×400, PNG RGBA, диапазон альфа 0…99 |
| `sc-bad.jpg`, повреждённый, 22 байта | `ImageCompressException(image_compress_failed)`, выходного файла нет |

minimo занимается видео. Фото для него отмечены как неприменимый сценарий. Сжатие PNG проверено как возможность кодера. Состав поддерживаемых форматов SmartCompressor остаётся в D-04.

## Повтор без Dart-пакета flutter_compress

Собрали отдельный debug APK из восьми Android-файлов `flutter_compress 2.0.1` и собственного диагностического MethodChannel. Скопированы `CompressionEngine.kt`, `CompressionConfig.kt`, `CompressionService.kt`, `ImageEngine.kt`, `ImageConfig.kt`, `MediaProbe.kt`, `SizeMath.kt` и `PluginFiles.kt`. Сервис присутствовал в исходниках из-за связей типов и не был зарегистрирован или запущен. В Dart-зависимостях остался Flutter SDK. Android Gradle использовал Media3 1.4.1, AndroidX Core KTX 1.15.0 и Kotlin Coroutines Android 1.8.1.

| Повторённый вход | Сопоставление с APK, где установлен полный пакет |
| --- | --- |
| `sc-fixture.mp4` | 1 987 590 байт, 240 кадров, 1280×720, AAC. SHA-256 отдельных закодированных видео- и аудиопотоков совпали |
| `sc-rotated.mp4` | 553 573 байта, 150 кадров, 640×360 с матрицей +90°, AAC. SHA-256 закодированных потоков совпали |
| `sc-exif.jpg`, с сохранением тегов | 308 809 байт, 800×1200, Orientation 1, дата и GPS. Файл совпал побайтно |
| `sc-alpha.png` | 1 730 байт, 600×400, RGBA, диапазон альфа 0…99. Файл совпал побайтно |

Оба MP4 полностью декодировались. SHA-256 контейнеров MP4 различаются, хотя их закодированные потоки совпадают. В содержимом второго APK отсутствуют `mp4box.all.min.js`, `mp4-muxer.js` и `flutter_compress_web.js`. Это проверка отделимости Android-исходников. Версии зависимостей фиксируют условия прогона.

## Какие исходники переносим

| Фрагмент и лицензия | Что используем в SmartCompressor |
| --- | --- |
| `CompressionEngine.kt` и `CompressionConfig.kt` из `flutter_compress`, MIT | Нативный Media3-исполнитель на один файл. Сохраняем параметры кодека, развязку отмены и callbacks, данные о фактическом выходе и удаление частичного файла. Входом служит наш профиль, имя и каталог конкретной попытки. [Движок](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/CompressionEngine.kt) · [Конфигурация](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/CompressionConfig.kt) |
| `SizeMath.kt` и `MediaProbe.kt`, MIT | Расчёт масштаба, битрейта и предварительных параметров. Проверяем фактические размеры, rotation и аудио по записанному файлу. Целевой размер обозначаем как прогноз до проверки байтов. При превышении лимита возвращаем причину и предлагаем другой профиль. [Расчёт](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/SizeMath.kt) · [Параметры медиа](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/MediaProbe.kt) |
| `ImageEngine.kt` и `ImageConfig.kt`, MIT | Декодирование с уменьшением, нормализация EXIF-ориентации, кодирование JPEG и ограниченное копирование тегов. PNG оставляем за границей утверждённого профиля до D-04. Политику хранения даты/GPS задаёт SmartCompressor, исход `keepExif` подтверждаем по записанному файлу. [Фотообработка](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/ImageEngine.kt) · [Конфигурация](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/ImageConfig.kt) |
| `PluginFiles.kt`, MIT | Вспомогательный код сравнительного стенда. В продукте эту роль выполняет `CodecFiles.kt` с приватным рабочим каталогом, контролируемым именем и проверкой коллизии. [Код путей в доноре](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/android/src/main/kotlin/com/compress/all/flutter_compress/PluginFiles.kt) |
| Тесты minimo, MIT | Сценарии для собственной очереди. Отменённая попытка игнорирует поздний callback и не публикует копию. Повтор запускается с новым ID. В отдельном тесте проверяем передачу битрейта в кодер, а на повёрнутом MP4 сверяем отображаемую геометрию. Код адаптера, `light_compressor_v2` и BLoC в продукт не входят. [Отмена](https://github.com/minimo-pro/minimo_video/blob/d6b462662b501e182d7dddef6583a207a0a50fa5/test/features/compression/video_compressor_cancellation_test.dart) · [Битрейт](https://github.com/minimo-pro/minimo_video/blob/d6b462662b501e182d7dddef6583a207a0a50fa5/test/features/compression/video_compressor_bitrate_test.dart) · [Лицензия minimo](https://github.com/minimo-pro/minimo_video/blob/d6b462662b501e182d7dddef6583a207a0a50fa5/LICENSE) |

## Что уже в app

- Шесть перечисленных Kotlin-файлов с MIT-уведомлением адаптированы в `media/codec`. `CodecFiles.kt`, Flutter ↔ Kotlin канал, `LocalMedia` и `MediaValidation` связывают их с нашей очередью, проверкой выхода и публикацией отдельной копии. Фоновый `CompressionService.kt` из диагностической сборки в этот перенос не вошёл. [Нативный код](../../../app/android/app/src/main/kotlin/com/example/smart_compressor/media/codec/) · [Лицензия в приложении](../../../app/android/app/src/main/assets/licenses/flutter_compress.txt) · [Очередь](../../../app/lib/local_jobs.dart).
- В приложении есть два профиля JPEG и H.264. Для каждого результата проверяются параметры медиа и записанные байты. Изменение размера оценивается сравнением с оригиналом. Режим с жёстким лимитом в МиБ и обработка PNG пока остаются возможностями стенда. [Профили и проверка](../../../app/android/app/src/main/kotlin/com/example/smart_compressor/media/LocalMedia.kt) · [Проверка приложения на файлах](../../docs/13-Implementation-status.md#наблюдения-на-устройстве).
- Готовые тестовые файлы minimo в приложение не скопированы. В стенде проверены отмена и следующий запуск, а в SmartCompressor отдельно проверен повтор после остановки процесса. Автоматизированный тест очереди на запоздавшее завершение после отмены остаётся отдельной проверкой. [Состояние проверки приложения](../../docs/13-Implementation-status.md#покрытие-и-оставшиеся-сценарии).

## Лицензии и границы выпуска

- Корневой MIT пакета `flutter_compress` покрывает выбранные авторские Android-файлы. В APK сравнительного стенда физически присутствуют `assets/flutter_assets/packages/flutter_compress/assets/mp4box.all.min.js` и `mp4-muxer.js`. В `assets/THIRD_PARTY_NOTICES.md` из архива 2.0.1 для них указаны BSD-3-Clause и MPL-2.0 соответственно. Поэтому берём только названные Android-исходники. В список поставки продукта Dart-пакет `flutter_compress`, веб-обвязка и эти ресурсы не входят. [MIT исходников](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/LICENSE) · [Манифест пакета](https://github.com/chenkaiHere/flutter_compress/blob/446659d305a9f2e0c7b0f7e8ad5f4059d61e5b1a/pubspec.yaml).
- Проверенный `app/build/app/outputs/flutter-apk/app-debug.apk` с SHA-256 `1d5031567c3d7967815e9a3a812463906bb8bfd8c8132bd57655562773140417` содержит `assets/licenses/flutter_compress.txt`. Все три веб-файла, включая собственный `flutter_compress_web.js`, отсутствуют. Проверка архива относится к этому debug APK и названным файлам. Аудит всего графа финальной поставки проверяется отдельно.
- Ограничение MIT/Apache-2.0 относится к новому заимствованному коду. Для MIT сохраняем copyright и текст лицензии. Для Apache-2.0 сохраняем текст лицензии и применимые атрибуции из `NOTICE`, если он есть, и отмечаем изменения в заимствованных файлах. В Gradle указаны Media3 1.4.1 и Coroutines Android 1.8.1. Flutter SDK относится к существующему каркасу, а диагностический декодер использовался только для проверки. [Gradle приложения](../../../app/android/app/build.gradle.kts) · [AndroidX Media](https://github.com/androidx/media/blob/release/LICENSE) · [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0).

## Данные для повтора

Оба исходных видео сохранены побайтно с [предыдущей проверки](04-Scenario-comparison.md#проверка-на-эмуляторе).

| Файл | SHA-256 |
| --- | --- |
| `sc-fixture.mp4` | `ec96693c441386ec7e551a724df204563d91735efe9cb4a3ff52f16273b6262b` |
| `sc-baseline.mp4` | `31550792d3d5e1b8b91f5daa39a6c5401dc2eb526780aae05cdf37f89ee41640` |
| `sc-rotated.mp4` | `30f214abadc0d3688a15e1edbf1f168c4f811c766f991f8732d7755731f484a1` |
| `sc-exif.jpg` | `bad7679da3ebf91991f5322a7145194549d6b1df537c4238a189e135a730e429` |
| `sc-alpha.png` | `e5e3d47b63b5075aae91bfb2bfd5e13f4fe2b63530d0ee00832350b2911bc017` |
| `sc-silent.mp4` | `594b1a27d30294872264314747f2abc02003648d315062d1c7eb72758be5539b` |
| `sc-low.mp4` | `68462bc10fd1104023adf39430bd9ac4b42f3e545afe592825ea4e8c6a606a5e` |
| `sc-long.mp4` | `5cb31450ac0001bd209d9a800287c960ab6a3c6fd8649f345b6251a99febd6a2` |
| `sc-invalid.mp4` | `a48054457f5c0a4c9e0623d7743dfec8e906bf0b234c278b9789cde0528f6f4d` |
| `sc-bad.jpg` | `279fb8afd5b9652cecf8ccb726bc87902086b49b96e1e01be8bfb716b5f4cc27` |

Локальный каталог пробы — `%TEMP%/smartcompressor-engine-probe-20261106`. В `fixtures/` лежат десять входов. `harness/` и `native_harness/` содержат исходники обеих сборок и lockfile. В `run-default/` и `run-native/` сохранены `probe.jsonl` с операциями и `inspection.json` с хешами, декодированием, размерами, ориентацией и параметрами аудио. Прогон и инспекция выполнялись через `device_probe.py` и `inspect_probe.py`. Граф зависимостей второй сборки сохранён в `native-gradle-runtime.txt`. При сверке отчёта повторно проверены SHA-256 десяти входов и 22 сохранённых файлов, декодирование всех сохранённых MP4 и совпадение хешей аудио- и видеопотоков для 720p и повёрнутого MP4 из двух APK. Для оценки скорости, нагрева и совместимости ARM64 нужен прогон на физическом телефоне. Фоновая работа, HDR, длинное VFR и Windows-исполнитель в эту пробу не входили.
