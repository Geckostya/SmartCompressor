package com.example.smart_compressor.media

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.io.RandomAccessFile

class Mp4CaptureMetadataTest {
    @Test fun rewritingDoesNotChangeOrdinaryContainerHeaderWidths() {
        val output = file(3794890272)
        try {
            val capture = Mp4CaptureMetadata.read(output)
            Mp4CaptureMetadata.apply(output, capture)
            RandomAccessFile(output, "r").use { reader ->
                var at = 0L
                var movies = 0
                while (at < reader.length()) {
                    reader.seek(at)
                    val size = reader.readInt().toLong() and 0xffffffffL
                    val type = ByteArray(4).also(reader::readFully).toString(Charsets.US_ASCII)
                    if (type == "moov") {
                        movies++
                        assertTrue("Ordinary moov stays a 32-bit-size atom", size > 8)
                        reader.seek(at + 8)
                        assertTrue(reader.readInt() > 8)
                    }
                    assertTrue(size > 8)
                    at += size
                }
                assertEquals(1, movies)
                assertEquals(reader.length(), at)
            }
            assertTrue(capture.same(Mp4CaptureMetadata.read(output)))
        } finally { output.delete() }
    }
    private fun untagged(metadata: ByteArray): File {
        val result = File.createTempFile("sc-untagged-", ".mp4")
        result.writeBytes(atom("ftyp", "isom0000".toByteArray()) + atom("mdat", ByteArray(16)) +
            atom("moov", date("mvhd", 0) + atom("trak", date("tkhd", 0) +
                atom("mdia", date("mdhd", 0) + atom("hdlr", ByteArray(8) + "vide".toByteArray()))) + metadata))
        return result
    }
    private fun bytes(block: (DataOutputStream) -> Unit) = ByteArrayOutputStream().also {
        DataOutputStream(it).use(block)
    }.toByteArray()
    private fun atom(type: String, body: ByteArray) = bytes {
        it.writeInt(body.size + 8); it.write(type.toByteArray(Charsets.ISO_8859_1)); it.write(body)
    }
    private fun date(type: String, value: Long, version: Int = 0) = atom(type, bytes {
        it.writeByte(version); it.write(ByteArray(3))
        if (version == 1) { it.writeLong(value); it.writeLong(value + 1) }
        else { it.writeInt(value.toInt()); it.writeInt((value + 1).toInt()) }
        it.write(ByteArray(12))
    })
    private fun file(date: Long, metadata: ByteArray = ByteArray(0), version: Int = 0): File {
        val file = File.createTempFile("sc-capture-", ".mp4")
        file.writeBytes(atom("ftyp", "isom0000".toByteArray()) + atom("mdat", ByteArray(256) { it.toByte() }) +
            atom("moov", date("mvhd", date, version) +
                atom("trak", date("tkhd", date + 100, version) + atom("mdia", date("mdhd", date + 200, version) +
                    atom("hdlr", ByteArray(8) + "vide".toByteArray()) +
                    atom("minf", atom("stbl", atom("stco", ByteArray(20) { (it + 6).toByte() }))))) + metadata))
        return file
    }
    @Test fun preservesActualDateAndLocationWithoutMovingMediaBytes() {
        val location = atom("©xyz", "\u0000\u0015\u0015\u00c7+55.7522+037.6156/".toByteArray(Charsets.ISO_8859_1))
        val day = atom("©day", "2024-04-03T10:11:12+03:00".toByteArray())
        val source = file(3794890272, atom("udta", location + day))
        val output = file(13)
        try {
            val prefix = output.readBytes().copyOfRange(0, 280)
            val wanted = Mp4CaptureMetadata.read(source)
            assertTrue(wanted.hasDate); assertTrue(wanted.hasLocation)
            Mp4CaptureMetadata.apply(output, wanted)
            assertTrue(wanted.same(Mp4CaptureMetadata.read(output)))
            assertArrayEquals(prefix, output.readBytes().copyOfRange(0, 280))
            assertEquals("free", output.readBytes().copyOfRange(284, 288).toString(Charsets.US_ASCII))
        } finally { source.delete(); output.delete() }
    }
    @Test fun disabledRemovesDateAndGpsEvenWhenEncoderCopiedThem() {
        val output = file(3794890272, atom("udta", atom("©xyz", "+55.7522+037.6156/".toByteArray())))
        try {
            Mp4CaptureMetadata.apply(output, null)
            val actual = Mp4CaptureMetadata.read(output)
            assertEquals(0, actual.creation); assertEquals(0, actual.modification)
            assertFalse(actual.hasLocation); assertTrue(actual.atoms.isEmpty())
            assertFalse(output.readBytes().toString(Charsets.ISO_8859_1).contains("+55.7522+037.6156/"))
        } finally { output.delete() }
    }
    @Test fun versionOneDatesAreNeverTruncatedTo32Bits() {
        val source = file(0x100000004, version = 1)
        val output = file(10, version = 1)
        val unsupported = file(10)
        try {
            val wanted = Mp4CaptureMetadata.read(source)
            Mp4CaptureMetadata.apply(output, wanted)
            assertTrue(wanted.same(Mp4CaptureMetadata.read(output)))
            assertThrows(IllegalArgumentException::class.java) { Mp4CaptureMetadata.apply(unsupported, wanted) }
        } finally { source.delete(); output.delete(); unsupported.delete() }
    }
    @Test fun onlyAllowlistedQuickTimeKeysAreCopiedWithTheirValuesAndTimezone() {
        val names = listOf("com.apple.quicktime.make", "com.apple.quicktime.creationdate", "com.apple.quicktime.location.ISO6709")
        val keys = atom("keys", bytes { out ->
            out.writeInt(0); out.writeInt(names.size)
            names.forEach { name -> val b = name.toByteArray(); out.writeInt(b.size + 8); out.writeBytes("mdta"); out.write(b) }
        })
        val values = listOf("PRIVATE MODEL", "2024-04-03T10:11:12+03:00", "+55.752200+037.615600+123.4/")
        val entries = values.mapIndexed { index, value -> atom(String(byteArrayOf(0, 0, 0, (index + 1).toByte()), Charsets.ISO_8859_1), atom("data", ByteArray(8) + value.toByteArray())) }
        val source = file(0, atom("meta", ByteArray(4) + keys + atom("ilst", entries.fold(ByteArray(0)) { a, b -> a + b })))
        val output = file(12)
        try {
            val wanted = Mp4CaptureMetadata.read(source)
            assertTrue(wanted.hasDate); assertTrue(wanted.hasLocation)
            assertFalse(wanted.atoms.single().toString(Charsets.UTF_8).contains("PRIVATE MODEL"))
            Mp4CaptureMetadata.apply(output, wanted)
            assertTrue(wanted.same(Mp4CaptureMetadata.read(output)))
        } finally { source.delete(); output.delete() }
    }
    @Test fun malformedBoxIsRejectedBeforeCommit() {
        val input = file(12)
        try {
            RandomAccessFile(input, "rw").use { it.writeInt(Int.MAX_VALUE) }
            assertThrows(IllegalArgumentException::class.java) { Mp4CaptureMetadata.read(input) }
        } finally { input.delete() }
    }
    @Test fun absentCaptureFieldsInQuickTimeMetaAreNotAReadFailure() {
        val input = untagged(atom("udta", atom("meta",
            atom("hdlr", ByteArray(8) + "mdir".toByteArray()) +
            atom("ilst", atom("©too", atom("data", ByteArray(8) + "Encoder".toByteArray()))))))
        try {
            val capture = Mp4CaptureMetadata.read(input)
            assertFalse(capture.hasDate); assertFalse(capture.hasLocation)
        } finally { input.delete() }
    }
    @Test fun threeGppLocationFollowsCapturePolicy() {
        val input = untagged(atom("udta", atom("loci", ByteArray(32))))
        val output = untagged(ByteArray(0))
        try {
            val capture = Mp4CaptureMetadata.read(input)
            assertTrue(capture.hasLocation)
            Mp4CaptureMetadata.apply(output, capture)
            assertTrue(capture.same(Mp4CaptureMetadata.read(output)))
            Mp4CaptureMetadata.apply(output, null)
            assertFalse(Mp4CaptureMetadata.read(output).hasLocation)
        } finally { input.delete(); output.delete() }
    }

    @Test fun itunesCaptureItemsWithoutKeysArePreservedAndUnrelatedTagsAreNotCopied() {
        val fields = atom("©day", atom("data", ByteArray(8) + "2024-04-03T10:11:12+03:00".toByteArray())) +
            atom("©xyz", atom("data", ByteArray(8) + "+55.7522+037.6156/".toByteArray())) +
            atom("©too", atom("data", ByteArray(8) + "PRIVATE MODEL".toByteArray()))
        for (prefix in listOf(ByteArray(0), ByteArray(4))) {
            val input = untagged(atom("udta", atom("meta", prefix + atom("hdlr", ByteArray(8) + "mdir".toByteArray()) + atom("ilst", fields))))
            val output = untagged(ByteArray(0))
            try {
                val capture = Mp4CaptureMetadata.read(input)
                assertTrue(capture.hasDate); assertTrue(capture.hasLocation)
                assertFalse(capture.atoms.any { it.toString(Charsets.UTF_8).contains("PRIVATE MODEL") })
                Mp4CaptureMetadata.apply(output, capture)
                assertTrue(capture.same(Mp4CaptureMetadata.read(output)))
            } finally { input.delete(); output.delete() }
        }
    }
}
