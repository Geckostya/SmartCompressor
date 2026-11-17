package com.example.smart_compressor.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Matrix
import android.graphics.Rect
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.view.Surface
import androidx.exifinterface.media.ExifInterface
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSpec
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.IOException
import androidx.media3.exoplayer.SeekParameters
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.util.UUID

/** Viewer resources have independent read leases and never own the encoder/queue. */
internal class MediaViewer(
    private val context: Context,
    messenger: BinaryMessenger,
    private val textures: TextureRegistry,
    private val uses: FileUseRegistry,
    private val keys: (Uri) -> Set<String>,
) : Closeable {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val sessions = mutableMapOf<String, Session>()
    private val channel = MethodChannel(messenger, "smartcompressor/viewer")
    private class Session(val fd: ParcelFileDescriptor, val stamp: SourceStamp, val lease: Closeable) : Closeable {
        var decoder: BitmapRegionDecoder? = null
        var orientation = 1
        var width = 0
        var height = 0
        var pixelAspect = 1f
        var texture: TextureRegistry.SurfaceTextureEntry? = null
        var surface: Surface? = null
        var player: ExoPlayer? = null
        var error: String? = null
        @Volatile var ptsUs: Long? = null
        override fun close() {
            player?.release(); surface?.release(); texture?.release()
            decoder?.recycle(); fd.close(); lease.close()
        }
    }
    init {
        channel.setMethodCallHandler { call, reply -> scope.launch {
            try {
                val id = call.argument<String>("session")
                val result: Any? = when (call.method) {
                    "open" -> open(Uri.parse(requireNotNull(call.argument<String>("uri"))),
                        call.argument<String>("sha256"), call.argument<String>("mime") == "video/mp4")
                    "close" -> { sessions.remove(id)?.let { release(it) }; null }
                    "photo" -> {
                        val session = requireNotNull(sessions[id])
                        withContext(Dispatchers.IO) { synchronized(session) {
                            photo(session, call.argument<Number>("zoom")!!.toDouble(),
                                call.argument<Number>("x")!!.toDouble(), call.argument<Number>("y")!!.toDouble())
                        } }
                    }
                    "state" -> requireNotNull(sessions[id]).let { session ->
                        checkRevision(session)
                        val player = requireNotNull(session.player)
                        mapOf("positionMs" to player.currentPosition, "durationMs" to player.duration.coerceAtLeast(0),
                            "playing" to player.isPlaying, "ready" to (player.playbackState == Player.STATE_READY),
                            "error" to session.error, "ptsUs" to session.ptsUs,
                            "width" to session.width, "height" to session.height, "pixelAspect" to session.pixelAspect)
                    }
                    "control" -> requireNotNull(sessions[id]).let { session ->
                        checkRevision(session)
                        val player = requireNotNull(session.player)
                        call.argument<Number>("positionMs")?.let { player.seekTo(it.toLong()) }
                        call.argument<Boolean>("playing")?.let { player.playWhenReady = it }
                        call.argument<Boolean>("audio")?.let { player.volume = if (it) 1f else 0f }
                        null
                    }
                    else -> { reply.notImplemented(); return@launch }
                }
                reply.success(result)
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: OutOfMemoryError) { reply.error("preview_resource_limit", "Для просмотра не хватило памяти. Очередь и оригинал сохранены.", null) }
            catch (failure: Exception) { reply.error("preview_unavailable", "Просмотр недоступен: нет доступа, файл изменился или декодер не поддерживает его.", null) }
        } }
    }
    // The provider may redact through a seekable descriptor whose pathname
    // is inaccessible. Play exactly the descriptor checked against the hash.
    private class PinnedVideo(private val session: Session) : BaseDataSource(false) {
        private var currentUri: Uri? = null
        private var position = 0L
        private var remaining = 0L

        override fun open(dataSpec: DataSpec): Long {
            transferInitializing(dataSpec)
            val available = session.stamp.bytes - dataSpec.position
            if (available < 0) throw IOException("Position beyond end of source")
            position = dataSpec.position
            remaining = if (dataSpec.length < 0) available else minOf(available, dataSpec.length)
            currentUri = dataSpec.uri
            transferStarted(dataSpec)
            return remaining
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (length == 0) return 0
            if (remaining == 0L) return -1
            val count = try {
                Os.pread(session.fd.fileDescriptor, buffer, offset, minOf(remaining, length.toLong()).toInt(), position)
            } catch (error: ErrnoException) {
                throw IOException("Cannot read media descriptor", error)
            }
            if (count <= 0) throw IOException("Media ended before its confirmed length")
            position += count
            remaining -= count
            bytesTransferred(count)
            return count
        }

        override fun getUri(): Uri? = currentUri

        override fun close() {
            if (currentUri == null) return
            currentUri = null
            transferEnded()
        }
    }

    private fun checkRevision(session: Session) {
        if (SourceStamp.read(session.fd) != session.stamp) {
            session.player?.pause()
            throw IllegalStateException("Source changed")
        }
    }
    private suspend fun open(uri: Uri, digest: String?, video: Boolean): Map<String, Any?> {
        require(uri.scheme == "content")
        val session = withContext(Dispatchers.IO) {
            val lease = uses.acquire(keys(uri), emptySet()) ?: throw IllegalStateException("File is in use")
            var fd: ParcelFileDescriptor? = null
            try {
                val view = if (android.os.Build.VERSION.SDK_INT >= 29 && uri.authority == android.provider.MediaStore.AUTHORITY &&
                    context.checkSelfPermission(android.Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED
                ) android.provider.MediaStore.setRequireOriginal(uri) else uri
                fd = context.contentResolver.openFileDescriptor(view, "r") ?: throw IllegalStateException("No source")
                val stamp = SourceStamp.read(fd) ?: throw IllegalStateException("Seekable source required")
                if (digest != null) {
                    require(digest.matches(Regex("[a-f0-9]{64}")))
                    val hash = java.security.MessageDigest.getInstance("SHA-256")
                    Os.lseek(fd.fileDescriptor, 0, OsConstants.SEEK_SET)
                    ParcelFileDescriptor.AutoCloseInputStream(ParcelFileDescriptor.dup(fd.fileDescriptor)).use { input ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val count = input.read(buffer)
                            if (count < 0) break
                            hash.update(buffer, 0, count)
                        }
                    }
                    require(hash.digest().joinToString("") { "%02x".format(it) } == digest) { "Saved bytes changed" }
                    require(SourceStamp.read(fd) == stamp)
                }
                Session(fd, stamp, lease).also {
                    if (!video) {
                        val path = SourceStamp.file(fd).path
                        it.orientation = ExifInterface(path).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)
                        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeFile(path, bounds)
                        require(bounds.outWidth > 0 && bounds.outHeight > 0)
                        it.width = bounds.outWidth; it.height = bounds.outHeight
                        it.decoder = BitmapRegionDecoder.newInstance(path, false)
                    }
                }
            } catch (failure: Throwable) { fd?.close(); lease.close(); throw failure }
        }
        val id = UUID.randomUUID().toString()
        sessions[id] = session
        try {
            if (video) {
                val entry = textures.createSurfaceTexture()
                session.texture = entry
                session.surface = Surface(entry.surfaceTexture())
                val player = ExoPlayer.Builder(context).build()
                session.player = player
                player.setSeekParameters(SeekParameters.EXACT)
                player.volume = 0f
                player.setVideoSurface(session.surface)
                player.addListener(object : Player.Listener {
                    override fun onPlayerError(error: androidx.media3.common.PlaybackException) {
                        session.error = "Декодер не смог открыть это видео"
                    }
                    override fun onVideoSizeChanged(size: androidx.media3.common.VideoSize) {
                        session.width = size.width; session.height = size.height
                        session.pixelAspect = size.pixelWidthHeightRatio
                        channel.invokeMethod("size", mapOf("session" to id, "width" to size.width,
                            "height" to size.height, "pixelAspect" to size.pixelWidthHeightRatio))
                    }
                })
                // Timestamp of the frame submitted to the video surface. This is
                // stronger than a seek request, but not a pixel/screen capture.
                player.setVideoFrameMetadataListener { presentationTimeUs, _, _, _ ->
                    session.ptsUs = presentationTimeUs
                }
                val item = MediaItem.fromUri(uri)
                val source = ProgressiveMediaSource.Factory { PinnedVideo(session) }.createMediaSource(item)
                player.setMediaSource(source)
                player.prepare()
            }
            val swapped = session.orientation in 5..8
            return mapOf("session" to id, "texture" to session.texture?.id(),
                "width" to if (swapped) session.height else session.width,
                "height" to if (swapped) session.width else session.height)
        } catch (failure: Throwable) { sessions.remove(id)?.let { release(it) }; throw failure }
    }
    private fun photo(session: Session, zoom: Double, cx: Double, cy: Double): ByteArray {
        checkRevision(session)
        val z = zoom.coerceIn(1.0, 65536.0) // JPEG dimensions bound useful pixel-level magnification.
        val x = cx.coerceIn(0.5 / z, 1.0 - 0.5 / z)
        val y = cy.coerceIn(0.5 / z, 1.0 - 0.5 / z)
        val matrix = Matrix().apply { when (session.orientation) {
            2 -> setScale(-1f, 1f)
            3 -> setRotate(180f)
            4 -> setScale(1f, -1f)
            5 -> { setRotate(90f); postScale(-1f, 1f) }
            6 -> setRotate(90f)
            7 -> { setRotate(-90f); postScale(-1f, 1f) }
            8 -> setRotate(-90f)
        } }
        val full = android.graphics.RectF(0f, 0f, session.width.toFloat(), session.height.toFloat())
        val oriented = android.graphics.RectF(full).also(matrix::mapRect)
        val inverse = Matrix().also { require(matrix.invert(it)) }
        val wanted = android.graphics.RectF(
            (oriented.left + (x - .5 / z) * oriented.width()).toFloat(),
            (oriented.top + (y - .5 / z) * oriented.height()).toFloat(),
            (oriented.left + (x + .5 / z) * oriented.width()).toFloat(),
            (oriented.top + (y + .5 / z) * oriented.height()).toFloat(),
        ).also(inverse::mapRect)
        val region = Rect(kotlin.math.floor(wanted.left).toInt().coerceIn(0, session.width - 1),
            kotlin.math.floor(wanted.top).toInt().coerceIn(0, session.height - 1),
            kotlin.math.ceil(wanted.right).toInt().coerceIn(1, session.width),
            kotlin.math.ceil(wanted.bottom).toInt().coerceIn(1, session.height))
        var sample = 1
        while (maxOf(region.width(), region.height()) / sample > 1536) sample *= 2
        val bitmap = requireNotNull(session.decoder?.decodeRegion(region, BitmapFactory.Options().apply { inSampleSize = sample }))
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        try {
            return ByteArrayOutputStream().use { stream ->
                rotated.compress(Bitmap.CompressFormat.JPEG, 92, stream)
                checkRevision(session)
                stream.toByteArray()
            }
        } finally { if (rotated !== bitmap) rotated.recycle(); bitmap.recycle() }
    }
    override fun close() {
        channel.setMethodCallHandler(null)
        scope.cancel()
        sessions.values.forEach { session ->
            session.player?.release(); session.player = null
            session.surface?.release(); session.surface = null
            session.texture?.release(); session.texture = null
            CoroutineScope(Dispatchers.IO).launch { synchronized(session) { session.close() } }
        }; sessions.clear()
    }
    private suspend fun release(session: Session) {
        session.player?.release(); session.player = null
        session.surface?.release(); session.surface = null
        session.texture?.release(); session.texture = null
        withContext(Dispatchers.IO) { synchronized(session) { session.close() } }
    }
}
