package com.example.smart_compressor.media

import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import java.io.File

/** Identity/revision of an open, seekable regular file. Never a content hash.
 * nanosecond ctime also changes when a same-size edit restores the old mtime.
 * Do not reuse a SHA result for pipes, slices or providers without this stamp. */
internal data class SourceStamp(
    val device: Long, val inode: Long, val bytes: Long,
    val modifiedSeconds: Long, val modifiedNanos: Long,
    val changedSeconds: Long, val changedNanos: Long,
) {
    val key: String get() = "$device:$inode"
    val signature: String get() = listOf(device, inode, bytes, modifiedSeconds,
        modifiedNanos, changedSeconds, changedNanos).joinToString(":")

    companion object {
        fun read(descriptor: ParcelFileDescriptor): SourceStamp? = runCatching {
            val stat = Os.fstat(descriptor.fileDescriptor)
            if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_size < 0) return null
            Os.lseek(descriptor.fileDescriptor, 0, OsConstants.SEEK_CUR)
            SourceStamp(stat.st_dev, stat.st_ino, stat.st_size,
                stat.st_mtim.tv_sec, stat.st_mtim.tv_nsec,
                stat.st_ctim.tv_sec, stat.st_ctim.tv_nsec)
        }.getOrNull()

        fun file(descriptor: ParcelFileDescriptor) = File("/proc/self/fd/${descriptor.fd}")

        fun canReopen(descriptor: ParcelFileDescriptor): Boolean = try {
            file(descriptor).inputStream().use { true }
        } catch (_: java.io.FileNotFoundException) {
            false
        }
    }
}
