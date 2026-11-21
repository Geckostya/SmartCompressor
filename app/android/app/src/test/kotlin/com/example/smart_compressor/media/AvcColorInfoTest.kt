package com.example.smart_compressor.media

import java.util.Base64
import org.junit.Assert.*
import org.junit.Test

class AvcColorInfoTest {
    private fun parse(value: String) = AvcColorInfo.read(Base64.getDecoder().decode(value))!!
    @Test fun pal_limited() {
        val value = parse("AAAAAWdkAA2ssgKDPz4C1BQYFQAAAwABAAADADwPFCpI")
        assertEquals(2, value.androidStandard)
        assertEquals(false, value.fullRange)
    }
    @Test fun pal_full() {
        val value = parse("AAAAAWdkAA2ssgKDPz4C3BQYFQAAAwABAAADADwPFCpI")
        assertEquals(2, value.androidStandard)
        assertEquals(true, value.fullRange)
    }
    @Test fun bt709() {
        val value = parse("AAAAAWdkAA2ssgKDPz4C1AQYBQAAAwABAAADADwPFCpI")
        assertEquals(1, value.androidStandard)
        assertEquals(false, value.fullRange)
    }
    @Test fun ntsc() {
        val value = parse("AAAAAWdkAA2ssgKDPz4C1BgYGQAAAwABAAADADwPFCpI")
        assertEquals(4, value.androidStandard)
        assertEquals(false, value.fullRange)
    }
    @Test fun unknown_matrix() {
        val value = parse("AAAAAWdkAA2ssgKDPz4C1BQYBQAAAwABAAADADwPFCpI")
        assertEquals(0, value.androidStandard)
        assertEquals(false, value.fullRange)
    }
    @Test fun normalizedBt601DoesNotMakePalAndNtscInterchangeable() {
        val pal = VideoColor(2, 2, 2, 3)
        val ntsc = VideoColor(4, 2, 2, 3)
        assertFalse(pal.agreesWith(ntsc))
        assertFalse(pal.preservedBy(ntsc))
        assertFalse(pal.preservedBy(pal.copy(range = 1)))
        assertFalse(pal.preservedBy(pal.copy(transfer = 6)))
    }
    @Test fun malformedAndAbsentNeverAssertPal() {
        for (size in 0..70) assertNull(AvcColorInfo.read(ByteArray(size)))
        assertNull(AvcColorInfo.read(ByteArray(65537)))
    }
    @Test fun exactFieldsCannotCollapseNtscIntoPalOrChangeRange() {
        val pal = AvcColorInfo(5, 6, 5, false)
        assertTrue(pal.preservedBy(pal))
        assertTrue(pal.preservedBy(pal.copy(matrix = 6)))
        assertEquals(2, pal.copy(matrix = 6).androidStandard)
        assertTrue(pal.preservedBy(pal.copy(transfer = 1))) // same transfer curve in H.273
        assertFalse(pal.preservedBy(AvcColorInfo(6, 6, 6, false)))
        assertFalse(pal.preservedBy(pal.copy(matrix = 1)))
        assertFalse(pal.preservedBy(pal.copy(fullRange = true)))
        assertFalse(pal.preservedBy(pal.copy(transfer = 16)))
    }
}
