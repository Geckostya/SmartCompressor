# Официальные источники и техническая сверка

[Старт](00-Start.md) · [Android](06-Android.md) · [Медиа](05-Media-and-preservation.md)

Источники Android в таблице сверены **4 ноября 2026 года**. Правила, зависящие от SDK и распространения, нужно проверить после выбора целевой матрицы. Источники по Flutter собраны в [базе знаний](../knowledge/android-ai/03-AI-workflow.md#14-первоисточники).

| ID | Прямая ссылка | Что сверено и где используется |
| --- | --- | --- |
| S-01 | [Photo Picker](https://developer.android.com/training/data-storage/shared/photo-picker) | Выбор отдельных медиа, облачные провайдеры, долговременные URI-разрешения и доступность picker; 06-Android |
| S-02 | [Access media files from shared storage](https://developer.android.com/training/data-storage/shared/media) | Различие доступа к своим/чужим медиа, IS_PENDING, системные операции корзины/удаления; 06-Android |
| S-03 | [Restrictions on starting a foreground service from the background](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start) | Ограничения фонового старта для target Android 12+; 06-Android |
| S-04 | [Behavior changes: apps targeting Android 15+](https://developer.android.com/about/versions/15/behavior-changes-15) | Тип mediaProcessing и ограничения длительности FGS; 06-Android |
| S-05 | [Support for long-running workers](https://developer.android.com/develop/background-work/background-tasks/persistent/how-to/long-running) | Длительные workers, FGS и квоты JobScheduler на Android 16; 06-Android |
| S-06 | [Notification runtime permission](https://developer.android.com/develop/ui/compose/notifications/notification-permission) | POST_NOTIFICATIONS на Android 13+, отличие разрешения уведомлений от запуска FGS; 06-Android |
| S-07 | [Optimize for Doze and App Standby](https://developer.android.com/training/monitoring-device-state/doze-standby) | Отложенная фоновая/сетевая активность и необходимость тестов; 06-Android |
| S-08 | [Local network permission](https://developer.android.com/privacy-and-security/local-network-permission) | Защиты локальной сети, target Android 17/API 37+, варианты доступа; 06-Android |
| S-09 | [Supported media formats](https://developer.android.com/media/platform/supported-formats) | Разделение encoder/decoder, контейнеров и версий платформы; 05-Media-and-preservation |

Не проверялись конкретные телефоны, библиотеки, Windows API, провайдеры галереи и каналы распространения. Предположения об их работе отмечены Т/О; выбор Windows/LAN является рекомендацией, а не результатом технической сертификации. Наличие установленного Obsidian проверено локально по исполняемому файлу и обработчику URI; открытие UI и фактическое отображение хранилища не выполнялись.
