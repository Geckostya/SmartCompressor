package com.example.smart_compressor.media

import org.junit.Assert.*
import org.junit.Test

class FileUseRegistryTest {
    @Test fun unrelatedFilesDoNotBlockOneAnother() {
        val registry = FileUseRegistry()
        registry.acquire(read = setOf("source:a"), write = setOf("job:a", "encoder"))!!.use {
            registry.acquire(read = setOf("copy:b"), write = setOf("original:b"))!!.use { }
            assertNull(registry.acquire(write = setOf("source:a")))
            assertNull(registry.acquire(write = setOf("encoder")))
        }
        registry.acquire(write = setOf("source:a", "encoder"))!!.close()
    }

    @Test fun sharedReadersPreventTrashUntilEveryReaderCloses() {
        val registry = FileUseRegistry()
        val first = registry.acquire(read = setOf("photo"))!!
        val second = registry.acquire(read = setOf("photo"))!!
        assertNull(registry.acquire(write = setOf("photo")))
        first.close()
        first.close()
        assertNull(registry.acquire(write = setOf("photo")))
        second.close()
        registry.acquire(write = setOf("photo"))!!.close()
    }

    @Test fun failedBatchAcquisitionDoesNotLeavePartialReservations() {
        val registry = FileUseRegistry()
        registry.acquire(write = setOf("busy"))!!.use {
            assertNull(registry.acquire(write = setOf("available", "busy")))
            registry.acquire(write = setOf("available"))!!.close()
        }
    }
}
