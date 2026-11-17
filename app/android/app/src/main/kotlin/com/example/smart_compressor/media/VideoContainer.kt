package com.example.smart_compressor.media

import java.io.File
import java.io.RandomAccessFile

internal val videoInputMimeTypes = setOf("video/mp4", "video/quicktime", "video/webm", "video/x-matroska", "video/3gpp")
internal fun jobMime(mime: String?): String? = if (mime in videoInputMimeTypes) "video/mp4" else mime

internal enum class VideoContainer(val label: String) {
    MP4("MP4"), MOV("MOV"), WEBM("WebM"), MATROSKA("MKV"), THREE_GP("3GP");

    val iso get() = this == MP4 || this == MOV || this == THREE_GP

    data class Inventory(val container: VideoContainer, val trackCount: Int, val hasDate: Boolean = false)

    companion object {
        fun detect(header: ByteArray, file: File): Inventory? = when {
            header.copyOf(4).contentEquals(byteArrayOf(0x1a, 0x45, 0xdf.toByte(), 0xa3.toByte())) ->
                EbmlTracks.read(file)
            String(header, 4, 4, Charsets.US_ASCII) == "ftyp" -> when (val brand = String(header, 8, 4, Charsets.US_ASCII)) {
                "qt  " -> Inventory(MOV, Mp4Tracks.count(file))
                else -> Inventory(if (brand.startsWith("3gp")) THREE_GP else MP4, Mp4Tracks.count(file))
            }
            String(header, 4, 4, Charsets.US_ASCII) in setOf("moov", "mdat", "wide", "free") ->
                Inventory(MOV, Mp4Tracks.count(file))
            else -> null
        }
    }
}

/** Count TrackEntry elements independently of the platform extractor, which can omit tracks. */
private object EbmlTracks {
    private fun invalid(): Nothing = throw MediaProblem("invalid_media", "Повреждена структура дорожек WebM/MKV")
    private data class Element(val id: Long, val start: Long, val end: Long)

    fun read(file: File): VideoContainer.Inventory = RandomAccessFile(file, "r").use { input ->
        fun vint(id: Boolean): Pair<Long, Boolean> {
            val first = input.read()
            if (first <= 0) invalid()
            val length = Integer.numberOfLeadingZeros(first) - 23
            if (id && length > 4) invalid()
            val mask = 128 shr (length - 1)
            var value = (if (id) first else first and (mask - 1)).toLong()
            repeat(length - 1) {
                val next = input.read()
                if (next < 0) invalid()
                value = (value shl 8) or next.toLong()
            }
            return value to (!id && value == (1L shl (length * 7)) - 1)
        }

        var remainingElements = 100_000
        fun children(start: Long, end: Long) = sequence {
            var position = start
            while (position < end) {
                if (--remainingElements < 0) invalid()
                input.seek(position)
                val (id) = vint(true)
                val (size, unknown) = vint(false)
                val payload = input.filePointer
                if (payload > end || (!unknown && size > end - payload)) invalid()
                if (unknown && id != 0x18538067L) invalid()
                position = if (unknown) end else payload + size
                yield(Element(id, payload, position))
            }
        }

        val fileElements = children(0, input.length()).iterator()
        val header = fileElements.next().takeIf { it.id == 0x1a45dfa3L } ?: invalid()
        val type = children(header.start, header.end).singleOrNull { it.id == 0x4282L } ?: invalid()
        if (type.end - type.start !in 1L..8L) invalid()
        input.seek(type.start)
        val container = when (ByteArray((type.end - type.start).toInt()).also(input::readFully).toString(Charsets.US_ASCII)) {
            "webm" -> VideoContainer.WEBM
            "matroska" -> VideoContainer.MATROSKA
            else -> invalid()
        }
        val segment = fileElements.asSequence().singleOrNull { it.id == 0x18538067L } ?: invalid()
        val sections = children(segment.start, segment.end).filter { it.id in setOf(0x1654ae6bL, 0x1549a966L) }.toList()
        val tracks = sections.singleOrNull { it.id == 0x1654ae6bL } ?: invalid()
        val count = children(tracks.start, tracks.end).count { it.id == 0xaeL }
        if (count == 0) invalid()
        val info = sections.singleOrNull { it.id == 0x1549a966L } ?: invalid()
        val date = children(info.start, info.end).any { it.id == 0x4461L } // DateUTC
        VideoContainer.Inventory(container, count, date)
    }
}
