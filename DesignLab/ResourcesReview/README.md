# Большие файлы, память и аудит интерфейса

Итерация после `3675bad9a2e8a8f527bc84139f3390027e152b8a`, та же draft-ветка PR #1. Работа в `C:/Projects/SmartCompressor`; незакоммиченных изменений до начала не было. Личный телефон не использовался. PR не объединялся, релиз не публиковался. Старый отчёт `DesignLab/MediaPicker/review` относится к предыдущей итерации.

## Ресурсный допуск

Удалены JPEG256МиБ/25Мп, MP4 4ГиБ/10минут, статический входной порог4K/60fps, default-квота Windows1ГиБ и process-memory cap1ГиБ. Signed int64 — граница представления размера, не гарантия обработки файла такой длины.

Передача и SHA потоковые. Приём оценивает место под вход и результат. Квота0 означает свободное место; остальные пользовательские квоты сохраняются. Schema1 значение1ГиБ трактуется как прежний default и переносится в0: старый формат не отличал ручной выбор от значения по умолчанию. Schema2 сохраняет явно заданный1ГиБ. Суммы резервов насыщаются, сравнения свободного места не переполняются. Оценка результата равна входу, это не ограничение его длины: фактическое исчерпание диска даёт ошибку без удаления оригинала.

JPEG требует полного растра. Android оценивает8байт/пиксель для двух ARGB буферов, учитывает native RAM за вычетом low-memory threshold и20% запаса. Windows проверяет16байт/пиксель и допускает worker75% доступной physical/commit памяти. Ошибки выделения также обрабатываются. Проверка JPEG проходит энтропию блоками64КиБ, сохраняя проверки маркеров, завершения и дополнительных данных.

Вместо общего короткого срока Windows контролирует2минуты без меняющегося счётчика байтов/фазы/кодирования. Media3 сохраняет60секунд без muxer samples. Передача контролирует простой; долгая свежая проверка результата перед GET сообщает действительно прочитанные байты. Ответ сервера без продвижения не продлевает ожидание. Отмена и восстановление остаются. Android также подчиняется ограничениям foreground service ОС.

Остаются JPEG sRGB, SDR MP4/H.264/AAC mono/stereo либо без звука, реальные возможности кодера, диск, память и адресное пространство. HDR/HEVC/TIFF/MP3 не объявлены поддержанными. Проверки цвета, геометрии, кадров, аудиотайминга и хешей не ослаблены; оригиналы сохраняются.

## Файлы и метод

Windows: Ryzen7 5800X3D,16logical CPU,32ГБ RAM, RTX3070Ti. Android: отдельный AVD SCResources, API29 google_apis x86_64, RAM4ГБ, userdata32ГБ, software GPU. Это не замер телефона. Debug, профиль compact. Платформы испытывались одновременно на одном хосте; Windows visual suite имел отдельный build directory. Release-speed сравнение не проводилось.

`app/tool/measure-media.ps1` запускает один opt-in `resource_benchmark_test.dart`: stdout/stderr, samples.jsonl и memory.json. Windows опрашивает только потомков теста app/worker, номинально100мс, WorkingSet/Private/OS high-water. Дополнительно worker сообщает точные lifetime peak WorkingSet и commit через K32GetProcessMemoryInfo: короткий процесс нельзя оценивать редким опросом. Суммарный пик — максимум одновременно наблюдавшейся суммы, не сумма независимых максимумов.

Android: app VmHWM/VmRSS из `/proc/<pid>/status`; PSS через dumpsys примерно каждые2секунды, codec services отдельно по PID. ADB увеличивает реальный интервал; PSS — наблюдённый максимум, не точный high-water. VmHWM включает Flutter/test startup. Старый sampler не находил services по имени: ноль codecPss не означает нулевой расход. Для длинного720 добавлен отдельный PID sampler во время кодирования, для4K исправлен основной sampler.

Время JSON начинается после предварительного входного SHA: Windows upload/encode/fresh-verify/download; Android fixture-copy/stage/encode/output и дополнительная проверка fixture source. Компиляция, начальное и заключительное повторное чтение original SHA не входят. Это время стенда, не чистого кодера: в частности4K Android содержит дополнительную6.74ГБ fixture-copy и медленное debug-Dart хеширование. Для повторного720 на SCReview и JPEG240 bulk-scan контрольные файлы независимо хеширует streaming toybox SHA; продуктовая проверка не менялась. Пиковая память содержит overhead debug/integration и сборщика. Финально original SHA проверяется снова, даже при отказе.

| Файл | Содержание | Байты / SHA-256 |
|---|---|---|
|photo-30mp.jpg|6000×5000, реальные пиксели синтетической test pattern|2412985 / `112d2dd52d1ac20c71b8dd68917beec09c67c12d2b4e2e3f52fd48104957c86f`|
|photo-240mp.jpg|16000×15000, плотный детерминированный RGB noise, GDI+ JPEG100; не padding|474439643 / `02edc9305df11081280b5a30c1e622830ea7bb24ea41e988725a9d5c923002fd`|
|tos-720-aac.mp4|Полный Tears of Steel,1280×534,24fps,734.166667с,17620кадров|372325230 / `5eed3c6ef2902f0771d7a1f7e96ca20fc8424b39b4d94983185775944dcd6ecc`|
|tos-4k-aac.mp4|Полный фильм3840×1714,24fps,734с,17616кадров, AVC High|6738678009 / `9720d354859613af148a9a78913f62fe01fef184a79638a60bc493c3be1449f2`|

Фильм: Blender Foundation / mango.blender.org, [CC-BY3.0](https://mango.blender.org/about/), [официальная карточка](https://studio.blender.org/projects/tears-of-steel/55f344892beb3300251b0172/?asset=5910). Полный хронометраж с титрами сохранён. [720 source](https://download.blender.org/demo/movies/ToS/tears_of_steel_720p.mov), [4K source](https://download.blender.org/demo/movies/ToS/tearsofsteel_4k.mov.zip). Видеопотоки скопированы без перекодирования, только звук преобразован в AAC. Оригинальный720 MOV содержит MP3: первый stream-copy MP4 корректно отклонён Windows unsupported_tracks; поддержку ради теста не расширяли. Каталожный copyright.txt относится к OST, не использован как лицензия фильма.

FFmpeg9.0.2 из [GyanD mirror](https://github.com/GyanD/codexffmpeg/releases/download/9.0.2/ffmpeg-9.0.2-essentials_build.7z), проверенный SHA архива `4705843ccaaf54257c16ad90f3e952ece33c17df964ecf7bfdbb0f49c7171077`. Неудачи первоначального генератора фикстур не считаются отказами приложения. Отдельный300МиБ MP4 с free box — синтетическая проверка byte path, не доказательство длительного видео или4ГиБ.

## Причина video_frame_loss

На API29 источник содержал30 реальных samples/кадров, результат26. Временный Media3 trace: decoder output30 → SurfaceTexture/VFP26 → encoder/muxer26. Это потеря ранних кадров между decoder surface и потребителем, не приблизительные metadata. API29 allow-frame-drop=0 уже запрашивался Media3. Decoder wrapper ограничивает одним число ещё не принятых surface кадров (getMaxPendingFrameCount=1), через DefaultAssetLoaderFactory: backpressure без изменения частоты. Временный trace удалён.

Color-сценарии прошли3/3 и повторно3/3 без trace. Настоящий720-фильм Android сохранил17620/17620 кадров и44100Гц stereo; результат159135265байт. Это проверка указанного эмулятора/кодека, не всех физических устройств. [Media3 decoder](https://raw.githubusercontent.com/androidx/media/1.4.1/libraries/transformer/src/main/java/androidx/media3/transformer/DefaultDecoderFactory.java), [asset loader](https://raw.githubusercontent.com/androidx/media/1.4.1/libraries/transformer/src/main/java/androidx/media3/transformer/DefaultAssetLoaderFactory.java).

## Аудит экранов

Сохранён AstraQueue: фон, зелёный выбор, крупные превью, адаптивная сетка, порядок превью → размер → тип → дата → имя. Не добавлялись фиктивные ETA/экономия/проценты. История скрывает только SHA-подтверждённое успешное уменьшение, сохраняет выбор и различает source/result.

Исправлены: повторная ссылка на задания и вводная инструкция; дубль заголовка «Компьютеры» при200%; длинная подпись переключателя сжатых; неоднозначное имя сброса; обновление свободного места вдали от значения; абзац состава диагностики; непрерывная Windows форма хранения; технические JPEG/битрейт/ориентация в сводке; место сохранения под длинными измерениями результата. Вторичное раскрывается, место и статус подняты. Ошибка чтения сведений получила явный повтор. Внешние поля диалогов16 вместо40 предотвращают разрыв слов на320/200%. Отмена, последствия очистки/корзины, полный fingerprint, предупреждения о потерях и подтверждение результата остаются видимыми. No-gain fixture исправлен на действительно больший результат.

Матрица native-render:360×800/100%,320×568/200%,1280×800/200%; media review также1280/100%. Главный/выбранное, ПК/приглашение, queued/waiting/cancelPending/publishing/no-gain/saved/error/cancelled, launch/result, недоступное назначение, история/диагностика, identity, закрытие спутника, setup/configured storage, offline/devices/empty jobs, settings error. Каталог/превью/выбор/настройки — media_ui_review. Fixtures не выдаются за реальные permissions/сеть. Конец lazy lists достигается несколькими layout-проходами.

Прочитанные источники: [Android content structure](https://developer.android.com/design/ui/mobile/guides/layout-and-content/content-structure), [Microsoft writing](https://learn.microsoft.com/en-us/windows/apps/design/style/writing-style), [NN/g progressive disclosure](https://www.nngroup.com/articles/progressive-disclosure/), [minimalist design](https://www.nngroup.com/articles/aesthetic-minimalist-design/), [Android accessibility](https://developer.android.com/design/ui/mobile/guides/foundations/accessibility), [NN/g heuristics](https://www.nngroup.com/articles/ten-usability-heuristics/). Смысловые группы, важное первым, конкретные действия, раскрываемые подробности, перенос и200% текст. PNG не подтверждают TalkBack/клавиатурный порядок/48dp hit areas; действия проверяются отдельно. Полная OEM/Android14 permission/TalkBack и физическая аппаратная приёмка не выполнены.

## Результаты

[Полные значения, SHA входов/выходов и OS-счётчики](measurements.json). В таблице время стенда, не чистого кодера. Windows RAM: точный worker WorkingSet / наблюдённая одновременная сумма app+worker. Android RAM: kernel app VmHWM; service PSS отдельно, без сложения независимых пиков.

| Платформа / вход | Итог / выход, байт | Время, с | RAM, МиБ |
|---|---|---:|---:|
|Windows JPEG30Мп|passed /970260|3.078|248.3 /479.8|
|Windows JPEG240Мп,474МБ|passed /109556240|98.599|2301.0 /2553.2|
|Windows720p,12:14|passed /142981454|84.890|124.2 /375.3|
|Windows4K,6.74ГБ,12:14|passed /2496263086|1444.020|332.8 /611.0|
|Android SCResources4ГБ JPEG30Мп|passed /740585|2.082|513.3|
|Android SCResources4ГБ JPEG240Мп, новая bulk-проверка|resource_limit, без результата|49.230|311.0|
|Android SCResources4ГБ720p,12:14|passed /159135265|710.883|372.3|
|Android SCReview2ГБ720p,12:14, полный PID sampler|passed /159135265|654.003|302.0; codec PSS40.6|
|Android SCResources4ГБ4K,6.74ГБ|local_video_size_unsupported, без результата|1939.656|365.1; codec PSS236.6|

SCReview — отдельный API29 x86_64 AVD2ГБ, также на software GPU. В дополнительном720-прогоне app sampled PSS239.8МиБ. Это другой стенд и более быстрый контроль fixture SHA, время/RSS не сравниваются как изменение производительности приложения. Старый JPEG240 до bulk scanner вернул тот же resource_limit за156.926с с RSS362.0МиБ; сохранён в JSON как исторический замер этой итерации.

Android4K **успешно staged** все6738678009байт, SHA и17616кадров проверены. Затем реальный encoder capability check отказал3840×1714; это не file_limit/duration_limit. Android JPEG240 проходит byte/header/stage проверки и отказывает по текущей памяти перед полным растром. Обе категории отказов — завершённые отрицательные испытания, не успешное кодирование и не незапущенные тесты. Все перечисленные случаи подтвердили originalUnchanged=true, Android также stagedSourceUnchanged=true. Место/память/кодек могут отказать на другом устройстве при других условиях.

Независимый ffprobe с **полным декодированием** подтвердил Windows source/output17620/17620 кадров для720 и17616/17616 для4K; геометрия,734с и AAC44100Гц stereo сохранены, stderr без ошибок. [720source](probe-720-source.json), [720copy](probe-720-windows-output.json), [4Ksource](probe-4k-source.json), [4Kcopy](probe-4k-windows-output.json). Исходники содержат настоящие кадры фильма на всём хронометраже, не free box.

Тот же независимый полный decode [Android720 output](probe-720-android-output.json) подтвердил17620кадров,1280×534,734.166667с и AAC44100Гц stereo; файл проверен по точному SHA результата043ec0ff…2252, ошибок декодирования не было.

### Регрессии и сборки

- Формат, analyze --fatal-infos,194 unit/widget — passed на финальном коде.
- Windows acceptance13passed/63platform skips; media UI5passed; navigation2passed; расширенный screen audit3passed, исправленные320/200 состояния повторены.
- Android API29 на4ГБ и2ГБ: acceptance67passed/9platform skips, включая JPEG marker boundary/trailing bytes и прежний падавший color case. Media catalog5passed; synthetic300МиБ1passed/1Windows-only skip; media UI4passed/1Windows-only skip; screen audit3passed; navigation2passed.
- Обычные `lib/main.dart` Android APK arm64/x64 и Windows debug собраны. Существующий debug certificate SHA256 `8254d3591e1cd4431b2f6e0f8a709a09c2ddd8be92a1f873f4344f5d4ef6302b` сохранён. Compatibility подписи с установленной версией телефона не проверялась. На физический телефон ничего не устанавливалось, данные не очищались.
- Положительная длительная Media3 проверка повторена на двух AVD с17620кадрами. Большие локальные испытания не подменяются обычной CI-сборкой; CI точного pushed commit проверяется отдельно.
- CI `0a04cec` прошёл полностью. На `e2a9aab` сборки Windows/Android, navigation и catalog прошли, но core завершился66passed/9skips/1failed: UI-тест смены места публикации прочитал прежний `failed` вместо `saved`. Тест ждал только окончания анимаций, хотя `checkDestination` и публикация асинхронны. Исправлено ожидание новой конечной записи журнала с конечным сроком45с и выводом записей при ошибке; требования `saved`, точного SHA результата и неизменного исходника сохранены. После исправления локально прошли анализатор, отдельный тест и весь Android core67passed/9skips. Продуктовый код и standalone APK от этого тестового изменения не менялись; окончательный CI указан в PR.

Standalone APK: `SmartCompressor-large-media-review-2026-11-13-v3.apk`,168856116байт, SHA256 `c1c0692babcc94117bc01c262038d5e04456f9e33fda5f3cf623df80b28ed4d4`. Это обычный main, не integration-test APK; архивом не упаковывался.

### Визуальное evidence и границы

Сохранены158 Android native-render PNG (132screen audit +26media review) и160Windows (132+28). Репозиторий содержит [репрезентативные кадры](screens/); полная матрица воспроизводится integration_test/screen_audit_test.dart и media_ui_review_test.dart с SC_UI_REVIEW=true. Android evidence теперь хранится в собственной внешней app-папке: code_cache очищается при обновлении test APK. Ширина/200%/отсутствие layout exceptions и доступность действий проверены тестами; независимый screenshot review существенных остаточных обрезок не нашёл.

Настоящий ordinary APK дополнительно установлен **только на SCReview**, wm840×1491 при420dpi (320dp), system font_scale2.0. Крупный повторный заголовок главного убран, «Выбрать файлы» и компактный whitelist помещаются вместе с навигацией: [реальный OS home](screens/android-os-home-320-2x.png). [Настройки](screens/android-os-settings-320-2x.png), [конец настроек](screens/android-os-settings-bottom-320-2x.png). Предупреждение об оригиналах сохранено. Последнее сокращение главного проверено отдельно после основной матрицы; остальные поверхности не менялись.

В logcat ordinary debug APK на software GPU AVD наблюдались Impeller GLES pipeline-link ошибки; затем интерфейс отрисовался. Это остаётся ограничением стенда/renderer-проверки: глобально Impeller не отключался, физическая GPU/SDK-приёмка не заявляется. TalkBack, OEM-просмотрщик, Android14 permissions, полный keyboard/motion/GPU audit и физический телефон не проверены. Первоначальная гипотеза о неточном metadata frame count опровергнута реальными samples; ошибка не скрыта ослаблением контроля.
