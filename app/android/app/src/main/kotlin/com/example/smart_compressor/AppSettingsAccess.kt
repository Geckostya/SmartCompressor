package com.example.smart_compressor

import android.app.NotificationManager
import android.content.Context
import android.os.Build
import android.os.StatFs
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException

/** Independent of the media-operation lock; never writes a queued profile. */
internal class AppSettingsAccess(private val context: Context) {
    private val file = AtomicFile(File(context.filesDir, "smartcompressor/preferences.json"))

    @Synchronized
    fun read(): String? = try {
        file.openRead().use { stream ->
            val bytes = ByteArray(4097)
            var used = 0
            while (used < bytes.size) {
                val count = stream.read(bytes, used, bytes.size - used)
                if (count < 0) break
                used += count
            }
            require(used <= 4096) { "Settings file is too large" }
            String(bytes, 0, used, Charsets.UTF_8)
        }
    } catch (_: FileNotFoundException) {
        if (!java.nio.file.Files.notExists(file.baseFile.toPath()) ||
            !java.nio.file.Files.notExists(File(file.baseFile.path + ".bak").toPath())) {
            throw java.io.IOException("Settings file is unavailable")
        }
        null
    }

    @Synchronized
    fun write(text: String) {
        val value = JSONObject(text)
        when (value.getInt("schema")) {
            1 -> require(value.get("compact") is Boolean)
            2, 3 -> require(value.get("photoCompact") is Boolean && value.get("videoCompact") is Boolean)
            else -> error("Unsupported settings schema")
        }
        require(value.get("keepPhotoMetadata") is Boolean)
        if (value.getInt("schema") == 3) {
            for (key in listOf("keepVideoMetadata", "copyBeforeCompression", "showCompressed")) {
                require(value.get(key) is Boolean)
            }
        }
        require(text.toByteArray(Charsets.UTF_8).size <= 4096)
        val parent = requireNotNull(file.baseFile.parentFile)
        check(parent.isDirectory || parent.mkdirs())
        val output = file.startWrite()
        try {
            output.write(text.toByteArray(Charsets.UTF_8))
            output.fd.sync()
            file.finishWrite(output)
        } catch (failure: Exception) {
            file.failWrite(output)
            throw failure
        }
        check(read() == text) { "Settings commit was not confirmed" }
    }

    @Suppress("DEPRECATION")
    fun info(): Map<String, Any?> {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return mapOf(
            "versionName" to info.versionName,
            "versionCode" to info.longVersionCode,
            "androidSdk" to Build.VERSION.SDK_INT,
            "notifications" to context.getSystemService(NotificationManager::class.java).areNotificationsEnabled(),
            "canManageMedia" to (Build.VERSION.SDK_INT >= 31 && android.provider.MediaStore.canManageMedia(context)),
            "mediaLocation" to (context.checkSelfPermission(android.Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED),
            "freeBytes" to StatFs(context.filesDir.path).availableBytes,
        )
    }
}
