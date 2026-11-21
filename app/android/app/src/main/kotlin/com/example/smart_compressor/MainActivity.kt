package com.example.smart_compressor

import android.Manifest
import com.example.smart_compressor.media.jobMime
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
    private var viewer: com.example.smart_compressor.media.MediaViewer? = null
    private var progress: EventChannel.EventSink? = null
    private var picker: MethodChannel.Result? = null
    private var catalogPermissionRequest: MethodChannel.Result? = null
    private val catalog by lazy { MediaCatalog(applicationContext) }
    private val catalogThumbnails = kotlinx.coroutines.sync.Semaphore(2)
    private val catalogHistory = kotlinx.coroutines.sync.Semaphore(1)
    private val catalogQueries = kotlinx.coroutines.sync.Semaphore(1)
    private val operations = mutableSetOf<Operation>()
    private val fileUses = com.example.smart_compressor.media.FileUseRegistry()
    private var foreground: ForegroundWorkService.Work? = null
    private var visible = false
    private var notificationRequest: MethodChannel.Result? = null
    private var locationRequest: MethodChannel.Result? = null
    private var trashRequest: TrashRequest? = null
    private var preparingTrash = false
    private val companion by lazy { CompanionCredentials(applicationContext) }
    private val appSettings by lazy { AppSettingsAccess(applicationContext) }

    private class Operation(val id: String?, val attempt: String? = null) {
        @Volatile var cancelled = false
    }

    private data class TrashRequest(
        val items: List<OriginalTrash.Item>,
        val excluded: List<Map<String, Any?>>,
        val reply: MethodChannel.Result,
        val lease: java.io.Closeable,
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val local = LocalMedia(applicationContext) { event ->
            // Validation runs on IO; EventSink must always run on the UI thread.
            runOnUiThread { progress?.success(event) }
        }
        media = local
        viewer = com.example.smart_compressor.media.MediaViewer(applicationContext, messenger,
            flutterEngine.renderer, fileUses, local::uriKeys)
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
                "inspectSavedMedia" -> scope.launch {
                    try {
                        val rows = call.argument<List<Map<String, Any?>>>("items") ?: emptyList()
                        reply.success(withContext(Dispatchers.IO) { SavedMediaAccess.inspect(applicationContext, rows) })
                    } catch (_: Exception) { reply.error("access", "Media availability could not be checked", null) }
                }
                "performanceCacheContext" -> scope.launch {
                    val value = withContext(Dispatchers.IO) {
                        try { PerformanceCacheContext.read(applicationContext) }
                        catch (_: Exception) { null }
                    }
                    reply.success(value)
                }
                "catalogAccess" -> reply.success(catalog.access())
                "catalogPerformance" -> reply.success(catalog.performance())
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
                "extendForegroundWork" -> scope.launch {
                    val work = foreground
                    if (work == null) reply.success(false)
                    else reply.success(withTimeoutOrNull(3000) {
                        ForegroundWorkService.extend(applicationContext, work,
                            call.argument<Boolean>("local") == true, call.argument<Boolean>("remote") == true).await()
                    } == true)
                }
                "endForegroundWork" -> {
                    endForegroundWork()
                    reply.success(null)
                }
                "configureNotifications" -> configureNotifications(reply)
                "requestMediaLocation" -> {
                    if (Build.VERSION.SDK_INT < 29 || checkSelfPermission(Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED) reply.success(true)
                    else if (!visible || locationRequest != null || picker != null || catalogPermissionRequest != null || trashRequest != null) reply.error("busy", "Другое системное окно уже открыто", null)
                    else {
                        locationRequest = reply
                        requestPermissions(arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION), MEDIA_LOCATION)
                    }
                }
                "openAppSettings" -> openAppSettings(reply)
                "openManageMediaSettings" -> {
                    if (Build.VERSION.SDK_INT < 31) reply.error("unsupported", "Этот доступ доступен с Android 12", null)
                    else try {
                        startActivity(Intent(Settings.ACTION_REQUEST_MANAGE_MEDIA, Uri.parse("package:$packageName")))
                        reply.success(null)
                    } catch (_: ActivityNotFoundException) {
                        reply.error("settings_unavailable", "Android не предоставил этот экран. Обычное подтверждение корзины остаётся доступно.", null)
                    }
                }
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
                    operations.filter { it.id == call.argument<String>("id") }.forEach {
                        it.cancelled = true
                        call.argument<String>("attempt")?.let(local::cancel)
                    }
                    reply.success(null)
                }
                "selectionThumbnail" -> thumbnail(local, call, reply)
                "selectionUriThumbnail" -> scope.launch {
                    catalogThumbnails.acquire()
                    try { reply.success(withContext(Dispatchers.IO) {
                        val start = System.nanoTime()
                        val uri = Uri.parse(call.text("uri"))
                        require(uri.scheme == "content" && jobMime(contentResolver.getType(uri)) in setOf("image/jpeg", "video/mp4"))
                        val bitmap = contentResolver.loadThumbnail(uri, android.util.Size(384, 384), null)
                        try { java.io.ByteArrayOutputStream().use { stream ->
                            bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 70, stream)
                            mapOf("bytes" to stream.toByteArray().takeIf { it.size <= 96 * 1024 },
                                "timings" to mapOf("milliseconds" to mapOf("thumbnail" to (System.nanoTime() - start) / 1_000_000.0), "passes" to mapOf("thumbnail" to 1)))
                        } } finally { bitmap.recycle() }
                    }) } catch (cancelled: CancellationException) { throw cancelled }
                    catch (_: Exception) { reply.success(null) }
                    catch (_: OutOfMemoryError) { reply.success(null) }
                    finally { catalogThumbnails.release() }
                }
                "stage", "prepareMetadata", "prepareUse", "closeSource", "refreshSelectionThumbnail", "checkLocalVideo", "checkDestination", "encode", "reservePublication", "publish", "matches", "preview", "photoPreview", "discard", "release",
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
        val permits = when (call.method) {
            "catalogThumbnail" -> catalogThumbnails
            "catalogHistoryMatch" -> catalogHistory
            else -> catalogQueries
        }
        if (!permits.tryAcquire()) {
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
                                try {
                                    val uri = catalog.uri(value)
                                    // A revoked grant for one URI must not discard other explicit selections.
                                    contentResolver.openAssetFileDescriptor(uri, "r")?.use { }
                                        ?: throw java.io.FileNotFoundException()
                                    local.selection(uri).also {
                                        require(it["mime"] in setOf("image/jpeg", "video/mp4"))
                                    }
                                } catch (cancelled: CancellationException) { throw cancelled }
                                catch (_: SecurityException) {
                                    mapOf("uri" to value, "errorCode" to "access", "error" to "Доступ к файлу изменился. Выберите его заново через Android.")
                                } catch (_: java.io.FileNotFoundException) {
                                    mapOf("uri" to value, "errorCode" to "source_missing", "error" to "Файл недоступен. Выберите его заново.")
                                } catch (_: IllegalArgumentException) {
                                    mapOf("uri" to value, "errorCode" to "unsupported_media", "error" to "Этот файл не поддерживается. Выберите другой JPEG или видео.")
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
            } finally { permits.release() }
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
        val operation = Operation(call.argument<String>("id"), call.argument<String>("attempt"))
        operations.add(operation) // Include descriptor acquisition in cancellation.
        scope.launch {
            var lease: java.io.Closeable? = null
            var completed = false
            try {
                val readKeys = withContext(Dispatchers.IO) {
                    operation.id?.let(local::sourceKeys).orEmpty() +
                        call.argument<String>("uri")?.let { local.uriKeys(Uri.parse(it)) }.orEmpty() +
                        if (call.method in setOf("checkTrash", "reconcileTrash")) trashItems(call)
                            .flatMap { local.uriKeys(it.target) + local.uriKeys(it.copy) }.toSet() else emptySet()
                }
                val writeKeys = operation.id?.let { setOf("job:$it") }.orEmpty() +
                    if (call.method == "encode") setOf("encoder") else emptySet()
                lease = fileUses.acquire(readKeys, writeKeys)
                    ?: throw MediaProblem("busy", "Этот файл используется другой операцией. Повторите после её завершения.")
                val value = when (call.method) {
                    "prepareMetadata" -> withContext(Dispatchers.IO) {
                        local.prepareMetadata(call.text("id"), Uri.parse(call.text("uri")))
                    }
                    "prepareUse" -> withContext(Dispatchers.IO) {
                        local.prepareUse(call.text("id"), call.argument<Boolean>("copy") == true,
                            call.argument<Boolean>("preserveMetadata") == true) { operation.cancelled }
                    }
                    "closeSource" -> withContext(Dispatchers.IO) { local.closeSource(call.text("id")); null }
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
                        local.checkLocalVideo(call.text("id"), call.argument<String>("colorConversion"))
                        null
                    }
                    "encode" -> local.encode(
                        call.text("id"), call.text("attempt"), call.text("sourceSha256"),
                        call.argument<Boolean>("keepPhotoMetadata") == true,
                        call.argument<Boolean>("compact") == true,
                        call.argument<Boolean>("keepVideoMetadata") == true,
                        call.argument<String>("colorConversion"),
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
                                    it["sourceSha256"] as? String, it["countFrames"] == true, it["keepPhotoMetadata"] == true, it["keepVideoMetadata"] == true, it["colorConversion"] as? String,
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
                                LocalMedia.PreparedCheck(it["sourceSha256"] as? String, it["countFrames"] == true, it["keepPhotoMetadata"] == true, it["keepVideoMetadata"] == true, it["colorConversion"] as? String)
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
                completed = true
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
                    e is IOException -> {
                        android.util.Log.w("SmartCompressor", "${call.method}: ${e.javaClass.simpleName} at ${e.stackTrace.take(5).joinToString()}")
                        reply.error("io", "Не удалось прочитать или записать файл", null)
                    }
                    else -> reply.error("media_failed", "Не удалось обработать этот файл", null)
                }
            } finally {
                if (!completed && lease != null && call.method in setOf("encode", "prepareUse", "remotePaths", "verifyReturn")) {
                    operation.id?.let(local::closeSource)
                }
                operations.remove(operation)
                lease?.close()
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
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/jpeg", "video/*"))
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
                        withContext(Dispatchers.IO) {
                            val trash = OriginalTrash(applicationContext, local)
                            request.items.map { item ->
                                val observed = trash.reconcile(item)
                                if (observed["state"] == "kept") observed + mapOf("state" to "denied") else observed
                            }
                        }
                    } else {
                        withContext(Dispatchers.IO) {
                            val trash = OriginalTrash(applicationContext, local)
                            request.items.map(trash::apply)
                        }
                    }
                    request.reply.success(request.excluded + outcomes)
                } finally {
                    request.lease.close()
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
        require(rows.size in 1..2000)
        val items = rows.map(OriginalTrash.Item::parse)
        require(items.map { it.id }.toSet().size == items.size)
        return items
    }

    @Suppress("DEPRECATION")
    private fun requestTrash(local: LocalMedia, call: MethodCall, reply: MethodChannel.Result) {
        if (preparingTrash || trashRequest != null || catalogPermissionRequest != null) {
            reply.error("busy", "Дождитесь завершения текущей операции", null)
            return
        }
        preparingTrash = true
        scope.launch {
            val held = mutableMapOf<String, java.io.Closeable>()
            try {
                val items = trashItems(call)
                val trash = OriginalTrash(applicationContext, local)
                val checks = mutableMapOf<OriginalTrash.Item, Map<String, Any?>>()
                val effective = mutableListOf<OriginalTrash.Item>()
                for (group in items.groupBy { it.target }.values) {
                    val consistent = group.map { it.sourceHash }.distinct().size == 1 && group.map { it.copyOnly }.distinct().size == 1
                    val keys = withContext(Dispatchers.IO) {
                        group.flatMap { if (it.copyOnly) emptySet() else local.uriKeys(it.copy) }.toSet() to
                            (local.uriKeys(group.first().target) + group.map { "job:${it.id}" })
                    }
                    val lease = if (consistent) fileUses.acquire(read = keys.first, write = keys.second) else null
                    if (lease != null) held[group.first().id] = lease
                    val checked = withContext(Dispatchers.IO) {
                        group.associateWith { item -> if (lease == null) mapOf("id" to item.id, "state" to "blocked",
                            "reason" to if (consistent) "file_in_use" else "source_changed") else trash.eligible(item) }
                    }
                    val valid = group.firstOrNull { checked.getValue(it)["state"] == "eligible" }
                    for (item in group) {
                        // Another verified output can guard this same original.
                        // Recheck source identity with that exact surviving copy.
                        val candidate = if (valid != null && !item.copyOnly) item.copy(copy = valid.copy, copyHash = valid.copyHash) else item
                        val check = if (lease != null && candidate != item) withContext(Dispatchers.IO) { trash.eligible(candidate) }
                            else checked.getValue(item)
                        checks[candidate] = check
                        effective += candidate
                    }
                    if (valid == null) held.remove(group.first().id)?.close()
                }
                val eligible = effective.filter { checks.getValue(it)["state"] == "eligible" }
                val excluded = checks.values.filter { it["state"] != "eligible" }
                if (eligible.isEmpty()) {
                    reply.success(excluded)
                } else {
                    val intent = trash.request(eligible)
                    val leases = held.values.toList()
                    trashRequest = TrashRequest(eligible, excluded, reply, java.io.Closeable { leases.forEach { it.close() } })
                    startIntentSenderForResult(intent.intentSender, TRASH_ORIGINALS, null, 0, 0, 0)
                    held.clear() // The Activity-result callback now owns the leases.
                }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                trashRequest = null
                reply.error("trash_unavailable", "Android не смог открыть запрос доступа к оригиналам", null)
            } finally {
                held.values.forEach { it.close() }
                preparingTrash = false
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
        operations.toList().forEach { operation ->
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
        if (requestCode == MEDIA_LOCATION) {
            locationRequest?.success(results.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            locationRequest = null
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
        locationRequest?.error("access", "Запрос доступа прерван", null)
        locationRequest = null
        endForegroundWork()
        cancelNativeWork()
        scope.cancel()
        trashRequest?.lease?.close()
        media?.closeSources()
        viewer?.close()
        super.onDestroy()
    }

    private fun MethodCall.text(key: String) = requireNotNull(argument<String>(key))

    companion object {
        private const val PICK_MEDIA = 410
        private const val TRASH_ORIGINALS = 411
        private const val NOTIFICATIONS = 412
        private const val CATALOG_PERMISSION = 413
        private const val MEDIA_LOCATION = 414
    }
}
