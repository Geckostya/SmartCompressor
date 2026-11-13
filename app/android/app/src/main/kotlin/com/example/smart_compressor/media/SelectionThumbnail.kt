package com.example.smart_compressor.media

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaMetadataRetriever
import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest

/** Small, private derivatives of a validated staged input. Never public media. */
internal class SelectionThumbnail {
    companion object {
        const val EDGE = 384
        const val MAX_BYTES = 96 * 1024
        private val digestPattern = Regex("^[a-f0-9]{64}$")
    }
    private val lock = Any()

    fun read(folder: File, sourceDigest: String): ByteArray? = synchronized(lock) {
        if (!digestPattern.matches(sourceDigest) || !folder.isDirectory) return@synchronized null
        val identity = readSmall(AtomicFile(File(folder, "selection-thumb.identity")), 160)
            ?.toString(Charsets.US_ASCII)?.lines() ?: return@synchronized null
        if (identity.size != 4 || identity[0] != "1" || identity[1] != sourceDigest ||
            !digestPattern.matches(identity[2]) || identity[3].isNotEmpty()) return@synchronized null
        val bytes = readSmall(AtomicFile(File(folder, "selection-thumb.jpg")), MAX_BYTES)
            ?: return@synchronized null
        if (bytes.size < 4 || bytes[0] != 0xff.toByte() || bytes[1] != 0xd8.toByte() ||
            sha(bytes) != identity[2]) return@synchronized null
        bytes
    }

    /** Caller already validated and committed this immutable input copy. */
    fun prepare(folder: File, sourceDigest: String, details: MediaDetails, force: Boolean = false): Boolean {
        if (!force && read(folder, sourceDigest) != null) return true
        return try {
            val input = File(folder, "original")
            val bitmap = if (details.mime == "image/jpeg") {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(input)) { decoder, info, _ ->
                    check(info.mimeType == "image/jpeg")
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val width = info.size.width
                    val height = info.size.height
                    val edge = maxOf(width, height)
                    if (edge > EDGE) decoder.setTargetSize(
                        (width.toLong() * EDGE / edge).toInt().coerceAtLeast(1),
                        (height.toLong() * EDGE / edge).toInt().coerceAtLeast(1),
                    )
                }
            } else if (details.mime == "video/mp4") {
                val frames = MediaMetadataRetriever()
                try {
                    frames.setDataSource(input.path)
                    // The platform applies the MP4 display rotation. Do not rotate twice.
                    frames.getScaledFrameAtTime(
                        0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                        minOf(EDGE, details.displayWidth), minOf(EDGE, details.displayHeight),
                    )
                } finally { frames.release() }
            } else null
            if (bitmap == null) return false
            val bytes = try {
                check(bitmap.width in 1..EDGE && bitmap.height in 1..EDGE)
                var encoded: ByteArray? = null
                for (quality in listOf(80, 70, 60)) {
                    val output = ByteArrayOutputStream()
                    check(bitmap.compress(Bitmap.CompressFormat.JPEG, quality, output))
                    encoded = output.toByteArray().takeIf { it.size in 4..MAX_BYTES }
                    if (encoded != null) break
                }
                encoded
            } finally { bitmap.recycle() } ?: return false
            synchronized(lock) {
                write(AtomicFile(File(folder, "selection-thumb.jpg")), bytes)
                write(AtomicFile(File(folder, "selection-thumb.identity")),
                    ("1\n" + sourceDigest + "\n" + sha(bytes) + "\n").toByteArray(Charsets.US_ASCII))
            }
            true
        } catch (_: OutOfMemoryError) { false }
        catch (_: Exception) { false }
    }

    private fun readSmall(file: AtomicFile, limit: Int): ByteArray? = try {
        file.openRead().use { input ->
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(4096)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (out.size() + count > limit) return null
                out.write(buffer, 0, count)
            }
            out.toByteArray()
        }
    } catch (_: Exception) { null }

    private fun write(file: AtomicFile, bytes: ByteArray) {
        val stream = file.startWrite()
        try {
            stream.write(bytes)
            stream.fd.sync()
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
    }

    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it.toInt() and 0xff) }
}
