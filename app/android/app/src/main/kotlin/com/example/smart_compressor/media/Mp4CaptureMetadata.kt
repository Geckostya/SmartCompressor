package com.example.smart_compressor.media

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.io.RandomAccessFile

/** Capture timestamps/location and explicitly requested pixel aspect. Codec/sample tables and media data are never
 * loaded into memory or remuxed. Replacing moov at EOF leaves absolute chunk offsets
 * unchanged; the old moov becomes free. All offsets/sizes are 64 bit. */
internal object Mp4CaptureMetadata {
    private const val MAX_FIELD_BYTES = 64 * 1024
    private val charset = Charsets.ISO_8859_1
    private val selectedKeys = setOf("com.apple.quicktime.creationdate", "com.apple.quicktime.location.ISO6709")
    data class Capture(val creation: Long, val modification: Long, val atoms: List<ByteArray>,
        val headers: Map<String, Pair<Long, Long>> = emptyMap()) {
        val hasLocation get() = atoms.any {
            val raw = it.toString(charset)
            raw.startsWith("loci", 4) || raw.contains("©xyz") || raw.contains("com.apple.quicktime.location.ISO6709")
        }
        val hasDate get() = creation != 0L || headers.values.any { it.first != 0L } || atoms.any {
            val raw = it.toString(charset)
            raw.contains("©day") || raw.contains("com.apple.quicktime.creationdate")
        }
        fun same(other: Capture): Boolean = creation == other.creation && modification == other.modification &&
            headers.filterValues { it.first != 0L || it.second != 0L } == other.headers.filterValues { it.first != 0L || it.second != 0L } &&
            atoms.size == other.atoms.size && atoms.indices.all { atoms[it].contentEquals(other.atoms[it]) }
    }
    private data class Box(val start: Long, val size: Long, val header: Int, val type: String) {
        val body get() = start + header
        val end get() = start + size
    }
    private fun boxes(file: RandomAccessFile, start: Long, end: Long): List<Box> {
        val result = ArrayList<Box>()
        var at = start
        while (at < end) {
            require(end - at >= 8) { "Truncated MP4 box" }
            file.seek(at)
            val shortSize = file.readInt().toLong() and 0xffffffffL
            val kind = ByteArray(4).also(file::readFully).toString(charset)
            val header = if (shortSize == 1L) 16 else 8
            val size = when (shortSize) { 0L -> end - at; 1L -> file.readLong(); else -> shortSize }
            require(size >= header && size <= end - at) { "Invalid MP4 box size" }
            require(result.size < 16384) { "Excessive MP4 metadata boxes" }
            result += Box(at, size, header, kind)
            at += size
        }
        return result
    }
    private fun movie(file: RandomAccessFile): Box = boxes(file, 0, file.length()).filter { it.type == "moov" }.single()
    private fun field(file: RandomAccessFile, box: Box): ByteArray {
        require(box.size <= MAX_FIELD_BYTES) { "Capture metadata is too large" }
        return ByteArray(box.size.toInt()).also { file.seek(box.start); file.readFully(it) }
    }
    private fun times(file: RandomAccessFile, box: Box): Pair<Long, Long> {
        file.seek(box.body)
        val version = file.readUnsignedByte()
        require(version == 0 || version == 1)
        require(box.size - box.header >= if (version == 1) 20 else 12)
        file.skipBytes(3)
        return if (version == 1) (file.readLong() to file.readLong()).also {
            require(it.first >= 0 && it.second >= 0)
        } else (file.readInt().toLong() and 0xffffffffL) to (file.readInt().toLong() and 0xffffffffL)
    }
    private fun trackKind(file: RandomAccessFile, track: Box): String {
        val mdia = boxes(file, track.body, track.end).single { it.type == "mdia" }
        val handler = boxes(file, mdia.body, mdia.end).single { it.type == "hdlr" }
        require(handler.size - handler.header >= 12)
        file.seek(handler.body + 8)
        return ByteArray(4).also(file::readFully).toString(charset)
    }
    fun read(input: File): Capture = RandomAccessFile(input, "r").use { file ->
        val moov = movie(file)
        val children = boxes(file, moov.body, moov.end)
        val date = times(file, children.single { it.type == "mvhd" })
        val headers = linkedMapOf<String, Pair<Long, Long>>()
        for (track in children.filter { it.type == "trak" }) {
            val kind = trackKind(file, track)
            val trackChildren = boxes(file, track.body, track.end)
            val tkhd = trackChildren.single { it.type == "tkhd" }
            val mdia = trackChildren.single { it.type == "mdia" }
            val mdhd = boxes(file, mdia.body, mdia.end).single { it.type == "mdhd" }
            require("$kind:tkhd" !in headers) { "Ambiguous media track timestamps" }
            headers["$kind:tkhd"] = times(file, tkhd)
            headers["$kind:mdhd"] = times(file, mdhd)
        }
        val selected = ArrayList<ByteArray>()
        fun keep(atom: ByteArray) {
            require(selected.size < 4 && selected.sumOf { it.size } + atom.size <= 1024 * 1024) { "Ambiguous capture metadata" }
            selected += atom
        }
        fun metadata(box: Box) {
            // ISO meta is a FullBox; QuickTime also writes meta without the
            // version/flags word. Inspect that word rather than skipping a
            // genuine child's size. Neither variant requires capture tags.
            require(box.end - box.body >= 4) { "Truncated metadata header" }
            file.seek(box.body)
            val fullBox = file.readInt() == 0
            val entries = boxes(file, box.body + if (fullBox) 4 else 0, box.end)
            val keys = entries.singleOrNull { it.type == "keys" }
            val ilst = entries.singleOrNull { it.type == "ilst" } ?: return
            if (keys == null) {
                val selectedItems = boxes(file, ilst.body, ilst.end)
                    .filter { it.type == "©day" || it.type == "©xyz" }
                require(selectedItems.map { it.type }.distinct().size == selectedItems.size) { "Ambiguous capture item" }
                if (selectedItems.isNotEmpty()) {
                    val handler = entries.singleOrNull { it.type == "hdlr" }?.let { field(file, it) } ?: ByteArray(0)
                    val items = selectedItems.fold(ByteArray(0)) { bytes, item -> bytes + field(file, item) }
                    keep(atom("meta", ByteArray(4) + handler + atom("ilst", items)))
                }
                return
            }
            // The key list is small bounded metadata, independent of video size.
            require(keys.size <= MAX_FIELD_BYTES)
            file.seek(keys.body + 4)
            val count = file.readInt()
            require(count in 0..1024)
            val names = ArrayList<String>()
            repeat(count) {
                val start = file.filePointer
                val size = file.readInt()
                require(size >= 8 && size.toLong() <= keys.end - start)
                val namespace = file.readInt()
                val name = ByteArray(size - 8).also(file::readFully).toString(Charsets.UTF_8)
                names += if (namespace == 0x6d647461) name else ""
            }
            require(file.filePointer == keys.end)
            val chosen = ArrayList<Pair<String, ByteArray>>()
            boxes(file, ilst.body, ilst.end).forEach { entry ->
                val index = entry.type.toByteArray(charset).fold(0) { n, b -> (n shl 8) or (b.toInt() and 255) }
                names.getOrNull(index - 1)?.takeIf { it in selectedKeys }?.let { name ->
                    require(chosen.none { it.first == name }) { "Ambiguous capture key" }
                    chosen += name to field(file, entry)
                }
            }
            if (chosen.isEmpty()) return
            val keyPayload = bytes { out ->
                out.writeInt(0); out.writeInt(chosen.size)
                chosen.forEach { (name, _) ->
                    val encoded = name.toByteArray(Charsets.UTF_8)
                    out.writeInt(encoded.size + 8); out.writeInt(0x6d647461); out.write(encoded)
                }
            }
            val items = chosen.mapIndexed { index, (_, raw) ->
                raw.copyOf().also { value ->
                    val key = index + 1
                    repeat(4) { value[4 + it] = (key ushr (24 - it * 8)).toByte() }
                }
            }.fold(ByteArray(0)) { a, b -> a + b }
            val handler = entries.singleOrNull { it.type == "hdlr" }?.let { field(file, it) } ?: ByteArray(0)
            keep(atom("meta", ByteArray(4) + handler + atom("keys", keyPayload) + atom("ilst", items)))
        }
        for (child in children + boxes(file, 0, file.length()).filter { it.type == "meta" || it.type == "udta" }) {
            if (child.type == "meta") metadata(child)
            if (child.type == "udta") for (entry in boxes(file, child.body, child.end)) {
                when (entry.type) {
                    "©xyz", "©day", "loci" -> keep(field(file, entry))
                    "meta" -> metadata(entry)
                }
            }
        }
        Capture(date.first, date.second, selected, headers)
    }

    data class PixelAspect(val horizontal: Long, val vertical: Long) {
        init { require(horizontal in 1..0xffffffffL && vertical in 1..0xffffffffL) }
        val ratio get() = horizontal.toFloat() / vertical.toFloat()
        fun rotated(quarterTurn: Boolean) = if (quarterTurn) PixelAspect(vertical, horizontal) else this
    }

    /** Read only the visual sample entry, never search media bytes for an atom name. */
    fun readPixelAspect(input: File): PixelAspect? = RandomAccessFile(input, "r").use { file ->
        val moov = movie(file)
        val track = boxes(file, moov.body, moov.end).filter { it.type == "trak" }
            .single { trackKind(file, it) == "vide" }
        fun child(parent: Box, type: String) = boxes(file, parent.body, parent.end).single { it.type == type }
        val stsd = child(child(child(child(track, "mdia"), "minf"), "stbl"), "stsd")
        require(stsd.end - stsd.body >= 8)
        file.seek(stsd.body + 4); require(file.readInt() == 1) { "Ambiguous video sample descriptions" }
        val sample = boxes(file, stsd.body + 8, stsd.end).single()
        require(sample.type in setOf("avc1", "avc3", "hvc1", "hev1"))
        require(sample.end - sample.body >= 78)
        val entries = boxes(file, sample.body + 78, sample.end).filter { it.type == "pasp" }
        require(entries.size <= 1) { "Ambiguous pixel aspect" }
        entries.singleOrNull()?.let { aspect ->
            require(aspect.end - aspect.body == 8L)
            file.seek(aspect.body)
            PixelAspect(file.readInt().toLong() and 0xffffffffL, file.readInt().toLong() and 0xffffffffL)
        }
    }

    /** Own private candidate only. Caller must discard it on failure. */
    fun apply(
        output: File, capture: Capture?, pixelAspect: PixelAspect? = null, ntscColor: AvcColorInfo? = null,
    ) {
        RandomAccessFile(output, "rw").use { file ->
            val old = movie(file)
            val outerMetadata = boxes(file, 0, file.length()).filter { it.type == "meta" || it.type == "udta" }
            val originalLength = file.length()
            val scratch = ByteArray(128 * 1024)
            fun copy(start: Long, length: Long) {
                var at = start
                var remaining = length
                var target = file.filePointer
                while (remaining > 0) {
                    val n = minOf(remaining, scratch.size.toLong()).toInt()
                    file.seek(at); file.readFully(scratch, 0, n)
                    file.seek(target); file.write(scratch, 0, n)
                    at += n; target += n; remaining -= n
                }
            }
            fun write(box: Box, track: String? = null) {
                when (box.type) {
                    "moov", "trak", "mdia", "minf", "stbl", "stsd", "avc1", "avc3", "hvc1", "hev1" -> {
                        val start = file.filePointer
                        // Preserve the source header width. Small movie/track
                        // atoms do not need an extended-size representation.
                        val header = box.header
                        file.writeInt(if (header == 16) 1 else 0)
                        file.write(box.type.toByteArray(charset))
                        if (header == 16) file.writeLong(0)
                        val visual = box.type in setOf("avc1", "avc3", "hvc1", "hev1")
                        val prefix = if (visual) 78L else if (box.type == "stsd") 8L else 0L
                        require(box.end - box.body >= prefix)
                        val children = boxes(file, box.body + prefix, box.end)
                        val kind = if (box.type == "trak") trackKind(file, box) else track
                        // Parsing changes the shared cursor. Restore output position explicitly.
                        file.seek(start + header)
                        if (prefix > 0) copy(box.body, prefix)
                        for (child in children) {
                            if (child.type != "udta" && child.type != "meta" &&
                                !(visual && kind == "vide" && pixelAspect != null && child.type == "pasp") &&
                                !(visual && kind == "vide" && ntscColor != null && child.type == "colr")) write(child, kind)
                        }
                        if (visual && kind == "vide" && pixelAspect != null) {
                            file.write(atom("pasp", bytes { out ->
                                out.writeInt(pixelAspect.horizontal.toInt()); out.writeInt(pixelAspect.vertical.toInt())
                            }))
                        }
                        if (visual && kind == "vide" && ntscColor != null) {
                            // Media3 collapses BT.601 PAL and NTSC. Their SDR
                            // transfer and YUV coefficients match, but their
                            // primaries differ. Restore the source declaration.
                            // Output validation still rejects contradictory SPS.
                            file.write(atom("colr", bytes { out ->
                                out.writeBytes("nclx")
                                out.writeShort(ntscColor.primaries)
                                out.writeShort(if (ntscColor.transfer == 2) 6 else ntscColor.transfer)
                                out.writeShort(ntscColor.matrix)
                                out.writeByte(if (ntscColor.fullRange) 128 else 0)
                            }))
                        }
                        if (box.type == "moov" && capture != null && capture.atoms.isNotEmpty()) {
                            val atoms = capture.atoms.fold(ByteArray(0)) { a, b -> a + b }
                            file.write(atom("udta", atoms))
                        }
                        val end = file.filePointer
                        if (header == 16) { file.seek(start + 8); file.writeLong(end - start) }
                        else {
                            require(end - start <= 0xffffffffL) { "Movie metadata needs an extended-size header" }
                            file.seek(start); file.writeInt((end - start).toInt())
                        }
                        file.seek(end)
                    }
                    "mvhd", "tkhd", "mdhd" -> {
                        val target = file.filePointer
                        copy(box.start, box.size)
                        val end = file.filePointer
                        file.seek(target + box.header)
                        val version = file.readUnsignedByte()
                        require(version == 0 || version == 1)
                        file.seek(target + box.header + 4)
                        val wanted = if (box.type == "mvhd") capture?.let { it.creation to it.modification }
                            else capture?.headers?.get("$track:${box.type}")
                        val creation = wanted?.first ?: 0L
                        val modification = wanted?.second ?: 0L
                        if (version == 1) { file.writeLong(creation); file.writeLong(modification) }
                        else {
                            require(creation <= 0xffffffffL && modification <= 0xffffffffL) { "Date needs a version-1 MP4 header" }
                            file.writeInt(creation.toInt()); file.writeInt(modification.toInt())
                        }
                        file.seek(end)
                    }
                    else -> copy(box.start, box.size)
                }
            }
            file.seek(originalLength)
            write(old)
            file.fd.sync()
            // Commit only after the replacement is durable. No media bytes move.
            // A free atom is still readable raw bytes. Erase obsolete metadata
            // as well, so disabling GPS/date does not leave a recoverable copy.
            scratch.fill(0)
            for (obsoleteBox in listOf(old) + outerMetadata) {
                file.seek(obsoleteBox.start + 4); file.write("free".toByteArray(charset))
                file.seek(obsoleteBox.body)
                var obsolete = obsoleteBox.size - obsoleteBox.header
                while (obsolete > 0) {
                    val count = minOf(obsolete, scratch.size.toLong()).toInt()
                    file.write(scratch, 0, count); obsolete -= count
                }
            }
            file.fd.sync()
        }
        if (pixelAspect != null) require(readPixelAspect(output) == pixelAspect) { "MP4 pixel aspect verification failed" }
        val actual = read(output)
        val wanted = capture ?: Capture(0, 0, emptyList())
        require(wanted.same(actual)) { "MP4 capture metadata verification failed" }
    }
    private fun bytes(action: (DataOutputStream) -> Unit): ByteArray = ByteArrayOutputStream().also { buffer ->
        DataOutputStream(buffer).use(action)
    }.toByteArray()
    private fun atom(type: String, payload: ByteArray): ByteArray = bytes {
        it.writeInt(payload.size + 8); it.write(type.toByteArray(charset)); it.write(payload)
    }
}
