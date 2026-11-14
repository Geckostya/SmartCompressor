package com.example.smart_compressor

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.example.smart_compressor.media.GalleryDestination
import com.example.smart_compressor.media.LocalMedia
import com.example.smart_compressor.media.MediaProblem
import com.example.smart_compressor.media.OriginalTrash
import com.example.smart_compressor.media.codec.CompressionCancelledException
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import android.system.ErrnoException
import android.system.OsConstants

class MainActivity : FlutterActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var media: LocalMedia? = null
    private var progress: EventChannel.EventSink? = null
    private var picker: MethodChannel.Result? = null
    private var catalogPermissionRequest: MethodChannel.Result? = null
    private val catalog by lazy { MediaCatalog(applicationContext) }
    private val catalogPermits = kotlinx.coroutines.sync.Semaphore(3)
    private var active: Operation? = null
    private var foreground: ForegroundWorkService.Work? = null
    private var visible = false
    private var notificationRequest: MethodChannel.Result? = null
    private var trashRequest: TrashRequest? = null
    private val companion by lazy { CompanionCredentials(applicationContext) }
    private val appSettings by lazy { AppSettingsAccess(applicationContext) }

    private class Operation(val id: String?, val attempt: String? = null) {
        @Volatile var cancelled = false
    }

    private data class TrashRequest(
        val items: List<OriginalTrash.Item>,
        val excluded: List<Map<String, Any?>>,
        val reply: MethodChannel.Result,
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val local = LocalMedia(applicationContext) { progress?.success(it) }
        media = local
        EventChannel(messenger, "smartcompressor/media/progress").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    progress = events
                }
                override fun onCancel(arguments: Any?) { progress = null }
            },
        )
        MethodChannel(messenger, "smartcompressor/media").setMethodCallHandler { call, reply ->
            when (call.method) {
                "storageRoot" -> reply.success(local.root.path)
                "catalogAccess" -> reply.success(catalog.access())
                "requestCatalogAccess" -> requestCatalogAccess(reply)
                "catalogPage", "catalogThumbnail", "catalogResolve", "catalogHistoryMatch" -> catalogCall(local, call, reply)
                "cancelCatalogChecks" -> { catalog.cancelChecks(); reply.success(null) }
                "catalogPreview" -> {
                    try {
                        val uri = catalog.uri(call.text("uri"))
                        val mime = contentResolver.getType(uri)
                        require(mime in setOf("image/jpeg", "video/mp4"))
                        startActivity(Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, mime)
                            clipData = android.content.ClipData.newRawUri("", uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        })
                        reply.success(null)
                    } catch (_: Exception) {
                        reply.error("cannot_open", "Не удалось открыть просмотр. Проверьте доступ и наличие приложения для фото или видео.", null)
                    }
                }
                "pick" -> pick(reply, multiple = call.argument<Boolean>("multiple") != false)
                "beginForegroundWork" -> beginForegroundWork(call, reply)
                "endForegroundWork" -> {
                    endForegroundWork()
                    reply.success(null)
                }
                "configureNotifications" -> configureNotifications(reply)
                "openAppSettings" -> openAppSettings(reply)
                "readPreferences", "writePreferences", "settingsInfo", "galleryVolumes" -> settings(call, reply)
                "open" -> open(call, reply)
                "trashOriginals" -> requestTrash(local, call, reply)
                "cancelPublication" -> scope.launch {
                    try {
                        withContext(Dispatchers.IO) {
                            local.requestPublicationCancel(call.text("id"), call.text("attempt"))
                        }
                        reply.success(null)
                    } catch (failure: CancellationException) {
                        throw failure
                    } catch (_: Exception) {
                        reply.error("publication_cancel_failed", "Не удалось записать отмену сохранения", null)
                    }
                }
                "cancel" -> {
                    active?.takeIf { it.id == call.argument<String>("id") }?.let {
                        it.cancelled = true
                        call.argument<String>("attempt")?.let(local::cancel)
                    }
                    reply.success(null)
                }
                "selectionThumbnail" -> thumbnail(local, call, reply)
                "stage", "refreshSelectionThumbnail", "checkLocalVideo", "checkDestination", "encode", "reservePublication", "publish", "matches", "preview", "photoPreview", "discard", "release",
                "readPeer", "storePeer", "removePeer", "remotePaths", "verifyReturn", "discardInvalidPublication", "changePublicationDestination",
                "checkTrash", "reconcileTrash" -> execute(local, call, reply)
                else -> reply.notImplemented()
            }
        }
    }

    private fun requestCatalogAccess(reply: MethodChannel.Result) {
        if (!visible || catalogPermissionRequest != null || notificationRequest != null || picker != null || trashRequest != null) {
            reply.error("busy", "Другое системное окно уже открыто", null)
            return
        }
        catalogPermissionRequest = reply
        try {
            requestPermissions(catalog.permissions(), CATALOG_PERMISSION)
        } catch (_: Exception) {
            catalogPermissionRequest = null
            reply.error("catalog_unavailable", "Не удалось запросить доступ к медиатеке", null)
        }
    }

    private fun catalogCall(local: LocalMedia, call: MethodCall, reply: MethodChannel.Result) {
        // Bound in-flight decoding too: scrolling must not queue an entire library.
        if (!catalogPermits.tryAcquire()) {
            reply.error("catalog_busy", "Дождитесь загрузки медиатеки", null)
            return
        }
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    when (call.method) {
                        "catalogHistoryMatch" -> catalog.matches(call.text("uri"), call.text("sha256"))
                        "catalogPage" -> catalog.page(
                            call.argument<String>("kind") ?: "all",
                            call.argument<String>("sort") ?: "largest",
                            call.argument<Number>("offset")?.toInt() ?: 0,
                            call.argument<Number>("limit")?.toInt() ?: 60,
                        )
                        "catalogResolve" -> {
                            val uris = requireNotNull(call.argument<List<String>>("uris"))
                            require(uris.size in 1..20)
                            uris.distinct().map { value ->
                                val uri = catalog.uri(value)
                                // Opening verifies the current grant; metadata alone is not proof of access.
                                contentResolver.openAssetFileDescriptor(uri, "r")?.use { }
                                    ?: error("Media is unavailable")
                                local.selection(uri).also {
                                    require(it["mime"] in setOf("image/jpeg", "video/mp4"))
                                }
                            }
                        }
                        else -> catalog.thumbnail(call.text("uri"))
                    }
                }
                reply.success(result)
            } catch (failure: CancellationException) { throw failure }
            catch (_: SecurityException) {
                reply.error("catalog_access", "Доступ изменился. Обновите медиатеку или выберите файл через Android.", null)
            } catch (_: OutOfMemoryError) {
                if (call.method == "catalogThumbnail") reply.success(null)
                else reply.error("resource_limit", "Не хватило памяти для медиатеки", null)
            } catch (_: Exception) {
                if (call.method == "catalogThumbnail") reply.success(null)
                else reply.error("catalog_unavailable", "Медиатека недоступна. Выберите файл через Android.", null)
            } finally { catalogPermits.release() }
        }
    }

    private fun thumbnail(local: LocalMedia, call: MethodCall, reply: MethodChannel.Result) {
        scope.launch {
            try {
                reply.success(withContext(Dispatchers.IO) {
                    local.selectionThumbnail(call.text("id"), call.text("sourceSha256"))
                })
            } catch (failure: CancellationException) { throw failure }
            catch (_: OutOfMemoryError) { reply.success(null) }
            catch (_: Exception) { reply.success(null) }
        }
    }

    private fun execute(local: LocalMedia, call: MethodCall, reply: MethodChannel.Result) {
        if (active != null || trashRequest != null) {
            reply.error("busy", "Другая операция с файлом ещё выполняется", null)
            return
        }
        val operation = Operation(call.argument<String>("id"), call.argument<String>("attempt"))
        active = operation
        scope.launch {
            try {
                val value = when (call.method) {
                    "stage" -> withContext(Dispatchers.IO) {
                        local.stage(
                            call.text("id"), Uri.parse(call.text("uri")), call.argument<String>("expectedDigest"),
                        ) { operation.cancelled }
                    }
                    "refreshSelectionThumbnail" -> withContext(Dispatchers.IO) {
                        local.refreshSelectionThumbnail(call.text("id"), call.text("sourceSha256"))
                    }
                    "checkDestination" -> withContext(Dispatchers.IO) {
                        local.checkDestination(call.text("mime"), call.argument<Map<*, *>>("destination"))
                        null
                    }
                    "checkLocalVideo" -> withContext(Dispatchers.IO) {
                        local.checkLocalVideo(call.text("id"))
                        null
                    }
                    "encode" -> local.encode(
                        call.text("id"), call.text("attempt"), call.text("sourceSha256"),
                        call.argument<Boolean>("keepPhotoMetadata") == true,
                        call.argument<Boolean>("compact") == true,
                    ) { operation.cancelled }
                    "reservePublication" -> withContext(Dispatchers.IO) {
                        local.reservePublication(
                            call.text("id"), call.text("attempt"), call.text("displayName"), call.text("mime"),
                            call.argument<Boolean>("allowCreate") == true,
                            call.argument<Map<*, *>>("destination"),
                        )
                    }
                    "publish" -> withContext(Dispatchers.IO) {
                        local.publish(
                            call.text("id"), call.text("attempt"), call.text("resultSha256"),
                            call.text("displayName"), call.text("mime"), Uri.parse(call.text("publicationUri")),
                            call.argument<Map<*, *>>("verifyPrepared")?.let {
                                LocalMedia.PreparedCheck(
                                    it["sourceSha256"] as? String, it["countFrames"] == true, it["keepPhotoMetadata"] == true,
                                )
                            },
                            call.argument<Map<*, *>>("destination"),
                        )
                    }
                    "changePublicationDestination" -> withContext(Dispatchers.IO) {
                        local.changePublicationDestination(
                            call.text("id"), call.text("attempt"), call.text("operation"), call.text("displayName"),
                            call.text("mime"), call.text("resultSha256"),
                            call.argument<String>("publicationUri")?.let(Uri::parse),
                            call.argument<Map<*, *>>("destination"), call.argument<Map<*, *>>("nextDestination"),
                            call.argument<Map<*, *>>("verifyPrepared")?.let {
                                LocalMedia.PreparedCheck(it["sourceSha256"] as? String, it["countFrames"] == true, it["keepPhotoMetadata"] == true)
                            },
                        )
                    }
                    "discardInvalidPublication" -> withContext(Dispatchers.IO) {
                        local.discardInvalidPublication(
                            call.text("id"), call.text("attempt"), call.text("displayName"),
                            call.text("mime"), call.argument<String>("publicationUri")?.let(Uri::parse),
                            call.argument<Map<*, *>>("destination"),
                        )
                    }
                    "matches" -> withContext(Dispatchers.IO) {
                        local.matches(Uri.parse(call.text("uri")), call.text("sha256"))
                    }
                    "preview" -> withContext(Dispatchers.IO) {
                        local.preview(call.text("id"), call.text("attempt"))
                    }
                    "photoPreview" -> withContext(Dispatchers.IO) {
                        local.photoPreview(Uri.parse(call.text("uri")), call.text("sha256"))
                    }
                    "discard" -> withContext(Dispatchers.IO) {
                        local.discard(call.text("id"), call.text("attempt"))
                    }
                    "release" -> withContext(Dispatchers.IO) {
                        local.release(call.text("id"))
                    }
                    "readPeer" -> withContext(Dispatchers.IO) { companion.read() }
                    "storePeer" -> withContext(Dispatchers.IO) { companion.write(call.text("value")) }
                    "removePeer" -> withContext(Dispatchers.IO) { companion.remove() }
                    "remotePaths" -> withContext(Dispatchers.IO) {
                        local.remotePaths(
                            call.text("id"), call.text("attempt"), call.text("sourceSha256"),
                            call.argument<Number>("bytes")?.toLong(),
                            call.argument<String>("resultSha256"),
                        )
                    }
                    "verifyReturn" -> withContext(Dispatchers.IO) {
                        local.verifyReturn(
                            call.text("id"), call.text("attempt"), call.text("sourceSha256"),
                            call.text("resultSha256"), requireNotNull(call.argument<Number>("bytes")).toLong(),
                        )
                    }
                    "checkTrash", "reconcileTrash" -> withContext(Dispatchers.IO) {
                        val trash = OriginalTrash(applicationContext, local)
                        trashItems(call).map {
                            if (call.method == "checkTrash") trash.eligible(it) else trash.reconcile(it)
                        }
                    }
                    else -> error("Unknown operation")
                }
                reply.success(value.takeUnless { it === Unit })
            } catch (e: CancellationException) {
                throw e
            } catch (_: OutOfMemoryError) {
                reply.error("resource_limit", "Не хватило памяти для обработки файла. Освободите память и повторите.", null)
            } catch (e: Exception) {
                val full = generateSequence<Throwable>(e) { it.cause }.take(16).any {
                    (it is ErrnoException && (it.errno == OsConstants.ENOSPC || it.errno == OsConstants.EDQUOT)) ||
                        (it is IOException && (it.message?.contains("ENOSPC") == true || it.message?.contains("EDQUOT") == true))
                }
                when {
                    full -> reply.error("no_space", "На телефоне мало места. Освободите место и повторите.", null)
                    e is MediaProblem -> reply.error(e.code, e.message, e.details)
                    e is CompressionCancelledException -> reply.error("cancelled", "Операция отменена", null)
                    e is SecurityException -> reply.error("access", "Доступ к файлу потерян", null)
                    e is IOException -> reply.error("io", "Не удалось прочитать или записать файл", null)
                    else -> reply.error("media_failed", "Не удалось обработать этот файл", null)
                }
            } finally {
                if (active === operation) active = null
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun pick(reply: MethodChannel.Result, multiple: Boolean) {
        if (picker != null || catalogPermissionRequest != null) {
            reply.error("picker_busy", "Системное окно выбора уже открыто", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/jpeg", "video/mp4"))
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        try {
            picker = reply
            startActivityForResult(intent, PICK_MEDIA)
        } catch (_: ActivityNotFoundException) {
            picker = null
            reply.error("picker_unavailable", "Системный выбор файлов недоступен", null)
        }
    }

    @Deprecated("Activity result used by FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == TRASH_ORIGINALS) {
            val request = trashRequest ?: return
            val local = media ?: return
            scope.launch {
                try {
                    val outcomes = if (resultCode != Activity.RESULT_OK) {
                        request.items.map { mapOf("id" to it.id, "state" to "denied") }
                    } else {
                        withContext(Dispatchers.IO) {
                            val trash = OriginalTrash(applicationContext, local)
                            request.items.map(trash::apply)
                        }
                    }
                    request.reply.success(request.excluded + outcomes)
                } finally {
                    trashRequest = null
                }
            }
            return
        }
        if (requestCode != PICK_MEDIA) return
        val reply = picker ?: return
        picker = null
        val local = media ?: return
        if (resultCode != Activity.RESULT_OK || data == null) {
            reply.success(emptyList<Any>())
            return
        }
        val uris = buildSet {
            data.data?.let(::add)
            data.clipData?.let { clip ->
                repeat(clip.itemCount) { add(clip.getItemAt(it).uri) }
            }
        }
        scope.launch {
            val selection = withContext(Dispatchers.IO) {
                uris.filter { it.scheme == "content" }.map { uri ->
                    runCatching {
                        contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    runCatching { local.selection(uri) }.getOrElse {
                        mapOf("uri" to uri.toString(), "name" to "Недоступный файл")
                    }
                }
            }
            reply.success(selection)
        }
    }

    private fun trashItems(call: MethodCall): List<OriginalTrash.Item> {
        val rows = requireNotNull(call.argument<List<Map<*, *>>>("items"))
        require(rows.size in 1..20)
        return rows.map(OriginalTrash.Item::parse)
    }

    @Suppress("DEPRECATION")
    private fun requestTrash(local: LocalMedia, call: MethodCall, reply: MethodChannel.Result) {
        if (active != null || trashRequest != null || catalogPermissionRequest != null) {
            reply.error("busy", "Дождитесь завершения текущей операции", null)
            return
        }
        val operation = Operation(null)
        active = operation
        scope.launch {
            try {
                val items = trashItems(call)
                val trash = OriginalTrash(applicationContext, local)
                val duplicates = items.groupingBy { it.target }.eachCount()
                val checks = withContext(Dispatchers.IO) {
                    items.associateWith {
                        if (duplicates.getValue(it.target) > 1) {
                            mapOf("id" to it.id, "state" to "blocked", "reason" to "duplicate_source")
                        } else trash.eligible(it)
                    }
                }
                val eligible = items.filter { checks.getValue(it)["state"] == "eligible" }
                val excluded = checks.values.filter { it["state"] != "eligible" }
                if (eligible.isEmpty()) {
                    reply.success(excluded)
                } else {
                    val intent = trash.request(eligible)
                    trashRequest = TrashRequest(eligible, excluded, reply)
                    startIntentSenderForResult(intent.intentSender, TRASH_ORIGINALS, null, 0, 0, 0)
                }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                trashRequest = null
                reply.error("trash_unavailable", "Android не смог открыть запрос доступа к оригиналам", null)
            } finally {
                active = null
            }
        }
    }

    private fun open(call: MethodCall, reply: MethodChannel.Result) {
        val uri = Uri.parse(call.text("uri"))
        try {
            require(uri.scheme == "content")
            startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, call.text("mime"))
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            })
            reply.success(null)
        } catch (_: Exception) {
            reply.error("cannot_open", "Файл не открывается на этом устройстве", null)
        }
    }

    private fun beginForegroundWork(call: MethodCall, reply: MethodChannel.Result) {
        val local = call.argument<Boolean>("local") == true
        val remote = call.argument<Boolean>("remote") == true
        if (foreground != null || (!local && !remote)) {
            reply.error("busy", "Фоновая задача уже выполняется", null)
            return
        }
        val work = ForegroundWorkService.Work(local, remote, ::interruptWork)
        foreground = work
        if (visible) ForegroundWorkService.begin(this, work) else work.ready.complete(false)
        scope.launch {
            val promoted = withTimeoutOrNull(4000) { work.ready.await() } == true
            if (!promoted) {
                ForegroundWorkService.end(this@MainActivity, work)
                if (!visible) interruptWork("background_stopped")
            }
            reply.success(promoted)
        }
    }

    private fun endForegroundWork() {
        foreground?.let { ForegroundWorkService.end(this, it) }
        foreground = null
    }

    private fun interruptWork(reason: String) {
        progress?.success(mapOf("workInterrupted" to reason))
        cancelNativeWork()
    }

    private fun cancelNativeWork() {
        active?.let { operation ->
            operation.cancelled = true
            operation.attempt?.let { media?.cancel(it) }
        }
    }

    private fun settings(call: MethodCall, reply: MethodChannel.Result) {
        scope.launch {
            try {
                val value = withContext(Dispatchers.IO) {
                    when (call.method) {
                        "readPreferences" -> appSettings.read()
                        "writePreferences" -> { appSettings.write(call.text("value")); null }
                        "galleryVolumes" -> GalleryDestination.volumes(applicationContext)
                        else -> appSettings.info()
                    }
                }
                reply.success(value)
            } catch (failure: CancellationException) {
                throw failure
            } catch (_: Exception) {
                reply.error("settings_unavailable", "Настройки недоступны. Проверьте хранилище и повторите.", null)
            }
        }
    }

    private fun openAppSettings(reply: MethodChannel.Result) {
        try {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
            reply.success(null)
        } catch (_: ActivityNotFoundException) {
            reply.error("settings_unavailable", "Android не смог открыть настройки приложения", null)
        }
    }

    private fun configureNotifications(reply: MethodChannel.Result) {
        if (catalogPermissionRequest != null || notificationRequest != null) {
            reply.error("busy", "Другое системное окно уже открыто", null)
            return
        }
        val notifications = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            !getPreferences(MODE_PRIVATE).getBoolean("notifications_requested", false)
        ) {
            notificationRequest = reply
            getPreferences(MODE_PRIVATE).edit().putBoolean("notifications_requested", true).apply()
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATIONS)
            return
        }
        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        try {
            startActivity(intent)
            reply.success(null)
        } catch (_: ActivityNotFoundException) {
            reply.success(notifications.areNotificationsEnabled())
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode == CATALOG_PERMISSION) {
            catalogPermissionRequest?.success(catalog.access())
            catalogPermissionRequest = null
        }
        if (requestCode == NOTIFICATIONS) {
            notificationRequest?.success(results.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            notificationRequest = null
        }
    }

    override fun onStart() {
        super.onStart()
        visible = true
    }

    override fun onStop() {
        visible = false
        if (foreground?.promoted == false) interruptWork("background_stopped")
        super.onStop()
    }

    override fun onDestroy() {
        catalogPermissionRequest?.error("catalog_cancelled", "Запрос доступа прерван", null)
        catalogPermissionRequest = null
        endForegroundWork()
        cancelNativeWork()
        scope.cancel()
        super.onDestroy()
    }

    private fun MethodCall.text(key: String) = requireNotNull(argument<String>(key))

    companion object {
        private const val PICK_MEDIA = 410
        private const val TRASH_ORIGINALS = 411
        private const val NOTIFICATIONS = 412
        private const val CATALOG_PERMISSION = 413
    }
}
