package com.example.smart_compressor.media

import org.junit.Assert.*
import org.junit.Test

class MediaTimingsTest {
    @Test fun combinedCopyShaIsOnePassAndAdditionalShaIsSeparate() {
        var now = 0L
        val timing = MediaTimings { now }
        timing.measure("copySha") { now += 70_000_000 }
        timing.measure("sha") { now += 20_000_000 }
        val report = timing.report()
        assertEquals(mapOf("copySha" to 1, "sha" to 1), report["passes"])
        assertEquals(mapOf("copySha" to 70.0, "sha" to 20.0), report["milliseconds"])
    }

    @Test fun nestedSampleWalksAreExcludedFromMetadataTimeEvenOnFailure() {
        var now = 0L
        val timing = MediaTimings { now }
        assertThrows(IllegalStateException::class.java) {
            timing.measure("metadata") {
                now += 10_000_000
                timing.measure("sampleWalks") { now += 70_000_000 }
                now += 20_000_000
                error("fixture")
            }
        }
        assertEquals(mapOf("sampleWalks" to 70.0, "metadata" to 30.0), timing.report()["milliseconds"])
    }
}
