package com.example.smart_compressor.media

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class Mp4TracksTest {
    private fun atom(type: String, payload: ByteArray = byteArrayOf(), extended: Boolean = false): ByteArray {
        val bytes = ByteArrayOutputStream()
        DataOutputStream(bytes).use {
            it.writeInt(if (extended) 1 else payload.size + 8)
            it.write(type.toByteArray(Charsets.US_ASCII))
            if (extended) it.writeLong(payload.size + 16L)
            it.write(payload)
        }
        return bytes.toByteArray()
    }

    private fun count(bytes: ByteArray): Int {
        val file = Files.createTempFile("sc-mp4-tracks-", ".mp4").toFile()
        return try {
            file.writeBytes(bytes)
            Mp4Tracks.count(file)
        } finally { file.delete() }
    }

    @Test fun physicalTracksCannotDisappearBehindAnExtractor() {
        assertEquals(3, count(atom("ftyp") + atom("moov", atom("trak") + atom("trak") + atom("trak"))))
    }

    @Test fun extendedAtomHeadersAreReadAs64BitLengths() {
        assertEquals(2, count(atom("ftyp") + atom("moov", atom("trak") + atom("trak"), true)))
    }

    @Test fun oversized64BitLengthIsRejectedWithoutOverflow() {
        val bytes = ByteArrayOutputStream()
        DataOutputStream(bytes).use { it.writeInt(1); it.writeBytes("moov"); it.writeLong(Long.MAX_VALUE) }
        assertEquals("invalid_media", assertThrows(MediaProblem::class.java) { count(bytes.toByteArray()) }.code)
    }

    @Test fun duplicateMovieAndTruncatedHeaderAreRejected() {
        assertThrows(MediaProblem::class.java) { count(atom("moov", atom("trak")) + atom("moov", atom("trak"))) }
        assertThrows(MediaProblem::class.java) { count(byteArrayOf(0, 0, 0, 1) + "moov".toByteArray() + byteArrayOf(0, 0)) }
    }
}
