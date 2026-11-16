package com.example.smart_compressor.media

import java.io.Closeable

/** Per-resource read/write leases. A codec is one resource; the whole app is not. */
internal class FileUseRegistry {
    private data class Use(var readers: Int = 0, var writer: Boolean = false)
    private val uses = mutableMapOf<String, Use>()

    @Synchronized
    fun acquire(read: Set<String> = emptySet(), write: Set<String> = emptySet()): Closeable? {
        val readers = read - write
        if (write.any { uses[it]?.let { state -> state.writer || state.readers > 0 } == true } ||
            readers.any { uses[it]?.writer == true }) return null
        write.forEach { uses.getOrPut(it) { Use() }.writer = true }
        readers.forEach { uses.getOrPut(it) { Use() }.readers++ }
        var closed = false
        return Closeable {
            synchronized(this) {
                if (!closed) {
                    closed = true
                    write.forEach { uses.getValue(it).writer = false }
                    readers.forEach { uses.getValue(it).readers-- }
                    uses.entries.removeAll { !it.value.writer && it.value.readers == 0 }
                }
            }
        }
    }
}
