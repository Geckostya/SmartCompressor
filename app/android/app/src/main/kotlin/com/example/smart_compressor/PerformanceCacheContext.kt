package com.example.smart_compressor

import android.content.Context
import android.os.Build
import android.util.AtomicFile
import java.io.File
import java.security.MessageDigest
import java.util.UUID

/** Installation-local, never a hardware identifier or a backed-up preference. */
internal object PerformanceCacheContext {
    @Synchronized fun read(context: Context): Map<String, String> {
        val marker = AtomicFile(File(context.noBackupFilesDir, "eta-installation-v2"))
        val previous = runCatching { marker.readFully().toString(Charsets.US_ASCII) }.getOrNull()
        val installation = previous?.takeIf { it.matches(Regex("[a-f0-9]{32}")) } ?: UUID.randomUUID().toString().replace("-", "").also {
            val stream = marker.startWrite()
            try { stream.write(it.toByteArray(Charsets.US_ASCII)); marker.finishWrite(stream) }
            catch (failure: Throwable) { marker.failWrite(stream); throw failure }
        }
        val environment = "$installation:${Build.VERSION.SDK_INT}:${Build.VERSION.INCREMENTAL}:eta-pipeline-v2"
        val digest = MessageDigest.getInstance("SHA-256").digest(environment.toByteArray()).joinToString("") { "%02x".format(it.toInt() and 255) }
        return mapOf("directory" to File(context.cacheDir, "eta-performance-v2").path, "installation" to digest)
    }
}
