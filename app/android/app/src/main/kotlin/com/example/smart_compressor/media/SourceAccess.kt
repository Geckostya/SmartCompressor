package com.example.smart_compressor.media

import android.content.ContentResolver
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.provider.MediaStore
import android.util.AtomicFile
import org.json.JSONObject
import java.io.Closeable
import java.io.File
import java.io.FileNotFoundException

/** Durable URI/revision recipes. FD numbers are process-local and NEVER journaled.
 * A regular seekable whole-file descriptor pins an inode while a codec reads it.
 * Every acquisition also reopens the URI to detect replacement/permission loss. */
internal class SourceAccess(private val context: Context, private val root: File) : Closeable {
    private val resolver get() = context.contentResolver
    private fun view(uri: Uri): Uri = if (Build.VERSION.SDK_INT >= 29 && uri.authority == MediaStore.AUTHORITY &&
        context.checkSelfPermission(android.Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED
    ) MediaStore.setRequireOriginal(uri) else uri
    data class Probe(val file: File, val stamp: SourceStamp?, val direct: Boolean)
    private data class Held(val descriptor: ParcelFileDescriptor, val stamp: SourceStamp)
    private val held = mutableMapOf<String, Held>()

    private fun recipe(id: String): AtomicFile {
        require(id.matches(Regex("[a-f0-9]{32}")))
        return AtomicFile(File(root, "media/$id/source-access.json"))
    }

    fun <T> probe(uri: Uri, action: (Probe) -> T): T {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        val asset = resolver.openAssetFileDescriptor(view(uri), "r")
            ?: throw MediaProblem("source_missing", "Нет доступа к исходнику")
        return asset.use {
            val stamp = SourceStamp.read(asset.parcelFileDescriptor)
            val direct = stamp != null && asset.startOffset == 0L &&
                (asset.declaredLength < 0 || asset.declaredLength == stamp.bytes)
            if (!direct || !SourceStamp.canReopen(asset.parcelFileDescriptor)) throw MediaProblem("working_copy_required", "Для этого источника нужна рабочая копия. Она будет создана только после вашего подтверждения.")
            val result = action(Probe(SourceStamp.file(asset.parcelFileDescriptor), stamp, direct))
            val current = resolver.openFileDescriptor(view(uri), "r")?.use { SourceStamp.read(it) }
            if (SourceStamp.read(asset.parcelFileDescriptor) != stamp || current != stamp) {
                throw MediaProblem("source_changed", "Исходник изменился во время чтения метаданных. Выберите его снова.")
            }
            result
        }
    }

    fun record(id: String, uri: Uri, signature: String?, direct: Boolean) {
        close(id)
        val record = recipe(id)
        val parent = requireNotNull(record.baseFile.parentFile)
        check(parent.isDirectory || parent.mkdirs())
        val output = record.startWrite()
        try {
            output.write(JSONObject().put("schema", 1).put("uri", uri.toString())
                .put("signature", signature).put("direct", direct).toString().toByteArray(Charsets.UTF_8))
            output.fd.sync()
            record.finishWrite(output)
        } catch (failure: Throwable) {
            record.failWrite(output)
            throw failure
        }
    }

    fun hasRecipe(id: String) = recipe(id).baseFile.isFile
    fun uri(id: String): Uri = Uri.parse(read(id).getString("uri"))
    fun keys(id: String): Set<String> {
        val record = read(id)
        return setOf("uri:${record.getString("uri")}") +
            record.optString("signature").takeIf { it.isNotEmpty() && it != "null" }
                ?.split(':')?.take(2)?.joinToString(":")?.let { setOf("file:$it") }.orEmpty()
    }
    private fun read(id: String): JSONObject = JSONObject(recipe(id).openRead().use {
        val buffer = ByteArray(65537)
        var count = 0
        while (count < buffer.size) {
            val n = it.read(buffer, count, buffer.size - count)
            if (n < 0) break
            count += n
        }
        require(count <= 65536) { "Invalid source recipe" }
        buffer.copyOf(count).toString(Charsets.UTF_8)
    })

    @Synchronized
    fun file(id: String): File {
        val record = read(id)
        if (!record.getBoolean("direct")) throw MediaProblem("working_copy_required", "Подтвердите создание рабочей копии этого файла.")
        val uri = Uri.parse(record.getString("uri"))
        val descriptor = try {
            resolver.openFileDescriptor(view(uri), "r")
        } catch (_: FileNotFoundException) {
            null
        } catch (_: SecurityException) {
            throw MediaProblem("source_missing", "Доступ к исходнику потерян. Выберите его снова.")
        }
            ?: throw MediaProblem("source_missing", "Исходник недоступен. Выберите его снова.")
        val stamp = SourceStamp.read(descriptor)
        if (stamp == null || stamp.signature != record.getString("signature")) {
            descriptor.close()
            close(id)
            throw MediaProblem("source_changed", "Исходник изменился после выбора. Выберите его снова и проверьте сводку.")
        }
        val previous = held[id]
        if (previous != null) {
            descriptor.close()
            if (SourceStamp.read(previous.descriptor) != stamp) {
                close(id)
                throw MediaProblem("source_changed", "Исходник изменился во время обработки")
            }
            return SourceStamp.file(previous.descriptor)
        }
        held[id] = Held(descriptor, stamp)
        return SourceStamp.file(descriptor)
    }

    fun check(id: String) { file(id) }

    @Synchronized
    fun close(id: String) { held.remove(id)?.descriptor?.close() }

    @Synchronized
    override fun close() {
        held.values.forEach { it.descriptor.close() }
        held.clear()
    }
}
