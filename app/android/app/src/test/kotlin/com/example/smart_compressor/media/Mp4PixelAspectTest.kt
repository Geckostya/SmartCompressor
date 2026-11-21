package com.example.smart_compressor.media

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import org.junit.Assert.*
import org.junit.Test

class Mp4PixelAspectTest {
    private fun bytes(action: (DataOutputStream) -> Unit) = ByteArrayOutputStream().also { DataOutputStream(it).use(action) }.toByteArray()
    private fun atom(type: String, body: ByteArray) = bytes { it.writeInt(body.size + 8); it.write(type.toByteArray()); it.write(body) }
    private fun aspect(h: Long, v: Long) = atom("pasp", bytes { it.writeInt(h.toInt()); it.writeInt(v.toInt()) })
    private fun date(type: String) = atom(type, ByteArray(24))
    private fun fixture(pasp: ByteArray = ByteArray(0)): File {
        val sample = atom("avc1", ByteArray(78) + pasp)
        val stsd = atom("stsd", bytes { it.writeInt(0); it.writeInt(1); it.write(sample) })
        val offsets = atom("stco", bytes { it.writeInt(0); it.writeInt(1); it.writeInt(24) })
        val video = atom("trak", date("tkhd") + atom("mdia", date("mdhd") +
            atom("hdlr", ByteArray(8) + "vide".toByteArray()) + atom("minf", atom("stbl", stsd + offsets))))
        return File.createTempFile("sc-pasp-", ".mp4").also {
            it.writeBytes(atom("ftyp", "isom0000".toByteArray()) + atom("mdat", ByteArray(256) { n -> n.toByte() }) + atom("moov", date("mvhd") + video))
        }
    }
    @Test fun absentIsNotInventedAndUnsignedValuesRoundTrip() {
        val file = fixture()
        try {
            assertNull(Mp4CaptureMetadata.readPixelAspect(file))
            val wanted = Mp4CaptureMetadata.PixelAspect(0xffffffffL, 0xfffffffeL)
            Mp4CaptureMetadata.apply(file, null, wanted)
            assertEquals(wanted, Mp4CaptureMetadata.readPixelAspect(file))
        } finally { file.delete() }
    }
    @Test fun exactAspectSurvivesMetadataOnAndOffWithoutMovingSamples() {
        val wanted = Mp4CaptureMetadata.PixelAspect(447558, 445631)
        val file = fixture(aspect(1, 1))
        try {
            val mediaPrefix = file.readBytes().copyOf(280)
            val capture = Mp4CaptureMetadata.read(file)
            for (keep in listOf(true, false)) {
                Mp4CaptureMetadata.apply(file, capture.takeIf { keep }, wanted)
                assertEquals(wanted, Mp4CaptureMetadata.readPixelAspect(file))
                assertArrayEquals(mediaPrefix, file.readBytes().copyOf(280))
            }
        } finally { file.delete() }
    }
    @Test fun quarterTurnInvertsAspectAndHalfTurnDoesNot() {
        val value = Mp4CaptureMetadata.PixelAspect(447558, 445631)
        assertEquals(value, value.rotated(false))
        assertEquals(Mp4CaptureMetadata.PixelAspect(445631, 447558), value.rotated(true))
        assertEquals(value, value.rotated(true).rotated(true))
    }
    @Test fun duplicateAndInvalidAspectsFailClosed() {
        for (payload in listOf(aspect(0, 1), aspect(1, 0), aspect(1, 1) + aspect(1, 2))) {
            val file = fixture(payload)
            try { assertThrows(IllegalArgumentException::class.java) { Mp4CaptureMetadata.readPixelAspect(file) } }
            finally { file.delete() }
        }
    }
    @Test fun unrelatedPaspBytesInsideMediaAreNotMetadata() {
        val file = fixture()
        try {
            java.io.RandomAccessFile(file, "rw").use { it.seek(30); it.write(aspect(4, 3)) }
            assertNull(Mp4CaptureMetadata.readPixelAspect(file))
        } finally { file.delete() }
    }
}
