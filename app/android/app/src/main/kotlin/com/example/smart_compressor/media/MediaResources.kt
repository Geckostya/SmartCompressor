package com.example.smart_compressor.media

import android.app.ActivityManager
import android.content.Context

/** A live allocation check, never a megapixel or compressed-byte product cap. */
internal object MediaResources {
    fun requireBitmapMemory(context: Context, width: Int, height: Int) {
        val bytes = try {
            // Decode/orientation can keep two ARGB rasters alive together.
            Math.multiplyExact(Math.multiplyExact(width.toLong(), height.toLong()), 8L)
        } catch (_: ArithmeticException) {
            throw MediaProblem("resource_limit", "Размер фото не помещается в адресное пространство")
        }
        val memory = ActivityManager.MemoryInfo()
        context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
        // On supported Android versions (API29+) bitmap pixels live in native
        // memory. Java maxMemory is not a ceiling for this native raster.
        val available = (memory.availMem - memory.threshold).coerceAtLeast(0)
        // Keep current VM/system headroom for codec scratch buffers and the UI.
        if (bytes <= 0 || bytes > available - available / 5) {
            throw MediaProblem("resource_limit", "Для фото сейчас не хватает памяти. Освободите память или используйте ПК.")
        }
    }
}
