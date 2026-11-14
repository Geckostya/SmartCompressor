package com.example.smart_compressor.media

import java.io.File
import java.io.RandomAccessFile

/** Count physical tracks too: MediaExtractor may omit timed metadata/subtitles. */
internal object Mp4Tracks {
    fun count(file: File): Int = RandomAccessFile(file, "r").use { input ->
        fun bad(): Nothing = throw MediaProblem("invalid_media", "Повреждена структура дорожек MP4")
        data class Box(val type: String, val payload: Long, val end: Long)
        fun box(start: Long, end: Long): Box {
            if (start < 0 || end - start < 8) bad()
            input.seek(start)
            val shortSize = input.readInt().toLong() and 0xffffffffL
            val type = ByteArray(4).also(input::readFully).toString(Charsets.US_ASCII)
            val header = if (shortSize == 1L) 16L else 8L
            if (end - start < header) bad()
            val size = when (shortSize) {
                0L -> end - start
                1L -> input.readLong()
                else -> shortSize
            }
            if (size < header || size > end - start) bad()
            return Box(type, start + header, start + size)
        }
        val bytes = input.length()
        var position = 0L
        var foundMovie = false
        var tracks = 0
        while (position < bytes) {
            val entry = box(position, bytes)
            position = entry.end
            if (entry.type != "moov") continue
            if (foundMovie) bad()
            foundMovie = true
            var child = entry.payload
            while (child < entry.end) {
                val nested = box(child, entry.end)
                child = nested.end
                if (nested.type == "trak") {
                    if (tracks == Int.MAX_VALUE) bad()
                    tracks++
                }
            }
        }
        if (!foundMovie || tracks == 0) bad()
        tracks
    }
}
