package com.example.smart_compressor

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.util.Size
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicLong
import com.example.smart_compressor.media.MediaValidation
import com.example.smart_compressor.media.SourceStamp
import com.example.smart_compressor.media.jobMime
import com.example.smart_compressor.media.videoInputMimeTypes

/** Read-only, paged device catalog. Never stages, hashes, or changes library files. */
internal class MediaCatalog(private val context: Context) {
    private val checks = AtomicLong()
    private val cacheHits = AtomicLong()
    private val hashPasses = AtomicLong()
    private val hashBytes = AtomicLong()
    private val cacheableReads = AtomicLong()
    private val thumbnailNanos = AtomicLong()
    private val thumbnailCalls = AtomicLong()
    fun performance(): Map<String, Long> = mapOf("cacheHits" to cacheHits.get(), "hashPasses" to hashPasses.get(),
        "hashBytes" to hashBytes.get(), "cacheableReads" to cacheableReads.get(),
        "thumbnailCalls" to thumbnailCalls.get(), "thumbnailMicros" to thumbnailNanos.get() / 1000)
    private data class Verified(val revision: SourceStamp, val matches: Boolean)
    private val verified = object : LinkedHashMap<String, Verified>(256, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Verified>?) = size > 256
    }
    fun cancelChecks() { checks.incrementAndGet() }
    private val resolver get() = context.contentResolver
    private fun granted(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun access(): Map<String, String> {
        val partial = Build.VERSION.SDK_INT >= 34 &&
            granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        fun state(permission: String) = when {
            granted(permission) -> "full"
            partial -> "limited"
            else -> "denied"
        }
        return if (Build.VERSION.SDK_INT >= 33) mapOf(
            "images" to state(Manifest.permission.READ_MEDIA_IMAGES),
            "videos" to state(Manifest.permission.READ_MEDIA_VIDEO),
        ) else {
            val state = if (granted(Manifest.permission.READ_EXTERNAL_STORAGE)) "full" else "denied"
            mapOf("images" to state, "videos" to state)
        }
    }

    fun permissions(): Array<String> = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO,
            Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
        )
        Build.VERSION.SDK_INT >= 33 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO,
        )
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }

    fun page(kind: String, sort: String, offset: Int, limit: Int): Map<String, Any> {
        require(kind in setOf("all", "image", "video"))
        require(sort in setOf("largest", "newest"))
        require(offset in 0..1_000_000 && limit in 1..60)
        val access = access()
        val types = buildList {
            if (kind != "video" && access["images"] != "denied") add(MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE)
            if (kind != "image" && access["videos"] != "denied") add(MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO)
        }
        if (types.isEmpty()) return mapOf("items" to emptyList<Any>(), "hasMore" to false)
        val columns = arrayOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.VOLUME_NAME,
            MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.Files.FileColumns.MEDIA_TYPE, MediaStore.Video.VideoColumns.DURATION,
        )
        val allowedMimes = (videoInputMimeTypes + "image/jpeg").joinToString(",") { "'$it'" }
        val filter = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${types.joinToString(",")}) AND " +
            "${MediaStore.MediaColumns.MIME_TYPE} IN ($allowedMimes) AND " +
            "${MediaStore.MediaColumns.IS_PENDING} = 0" +
            if (Build.VERSION.SDK_INT >= 30) " AND ${MediaStore.MediaColumns.IS_TRASHED} = 0" else ""
        val primary = if (sort == "largest") MediaStore.MediaColumns.SIZE else MediaStore.MediaColumns.DATE_MODIFIED
        val order = "$primary DESC, ${MediaStore.MediaColumns.VOLUME_NAME} ASC, ${MediaStore.MediaColumns._ID} ASC"
        val args = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, filter)
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, order)
            putInt(ContentResolver.QUERY_ARG_LIMIT, limit + 1)
            putInt(ContentResolver.QUERY_ARG_OFFSET, offset)
        }
        val rows = mutableListOf<Map<String, Any?>>()
        val collection = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        // Android 10 AOSP reads the URI's numeric SQLite limit, not structured
        // limit/offset arguments. PARAM_LIMIT is hidden in that SDK. Values here
        // are validated integers, never caller-provided SQL. OEM behavior still
        // needs device coverage; the client always reads at most limit + 1 rows.
        val cursor = if (Build.VERSION.SDK_INT == 29) {
            val paged = collection.buildUpon()
                .appendQueryParameter("limit", "$offset,${limit + 1}").build()
            resolver.query(paged, columns, filter, null, order)
        } else resolver.query(collection, columns, args, null)
        cursor?.use { cursor ->
            var inspected = 0
            while (inspected++ <= limit && cursor.moveToNext()) {
                val volume = cursor.getString(1) ?: continue
                val image = cursor.getInt(6) == MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE
                val collection = if (image) MediaStore.Images.Media.getContentUri(volume)
                    else MediaStore.Video.Media.getContentUri(volume)
                val uri = ContentUris.withAppendedId(collection, cursor.getLong(0))
                val aliases = runCatching { MediaStore.getDocumentUri(context, uri)?.toString() }
                    .getOrNull()?.let { listOf(it) }.orEmpty()
                rows.add(mapOf(
                    "uri" to uri.toString(),
                    "aliases" to aliases,
                    "name" to (cursor.getString(2) ?: "Медиафайл"),
                    "mime" to (jobMime(cursor.getString(3)) ?: if (image) "image/*" else "video/*"),
                    "bytes" to if (cursor.isNull(4)) null else cursor.getLong(4).takeIf { it >= 0 },
                    "modified" to if (cursor.isNull(5)) null else cursor.getLong(5),
                    "durationMs" to if (image || cursor.isNull(7)) null else cursor.getLong(7).takeIf { it >= 0 },
                ))
            }
        } ?: error("Media provider unavailable")
        return mapOf("items" to rows.take(limit), "hasMore" to (rows.size > limit))
    }

    fun uri(value: String): Uri {
        val uri = Uri.parse(value)
        val path = uri.pathSegments
        require(uri.scheme == "content" && uri.authority == MediaStore.AUTHORITY &&
            uri.query == null && uri.fragment == null && path.size == 4 &&
            path[0] in MediaStore.getExternalVolumeNames(context) &&
            path[1] in setOf("images", "video") && path[2] == "media" &&
            (path[3].toLongOrNull() ?: 0) > 0)
        return uri
    }

    fun thumbnail(value: String): ByteArray? {
        val start = System.nanoTime()
        try {
        val uri = uri(value)
        val bitmap = resolver.loadThumbnail(uri, Size(384, 384), null)
        try {
            return ByteArrayOutputStream().use {
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 75, it)) null
                else it.toByteArray().takeIf { bytes -> bytes.size <= 256 * 1024 }
            }
        } finally { bitmap.recycle() }
        } finally { thumbnailCalls.incrementAndGet(); thumbnailNanos.addAndGet(System.nanoTime() - start) }
    }

    /** Only known history candidates are hashed, one at a time in Flutter.
     * No library-wide hashing, staging, decoded bitmap, or persistent stale cache. */
    fun matches(value: String, expected: String): Boolean {
        require(expected.matches(Regex("[a-f0-9]{64}")))
        val generation = checks.get()
        val rawUri = uri(value)
        val uri = if (Build.VERSION.SDK_INT >= 29 && granted(Manifest.permission.ACCESS_MEDIA_LOCATION))
            MediaStore.setRequireOriginal(rawUri) else rawUri
        val asset = resolver.openAssetFileDescriptor(uri, "r") ?: return false
        asset.use {
            val stamp = SourceStamp.read(asset.parcelFileDescriptor)
            val wholeFile = stamp != null && asset.startOffset == 0L &&
                (asset.declaredLength < 0 || asset.declaredLength == stamp.bytes)
            // Files changed in the current filesystem timestamp quantum cannot
            // reuse verification. Leave a quiet interval even on coarse FUSE.
            val quiet = stamp != null && stamp.changedSeconds > 0 &&
                stamp.changedSeconds * 1000 + stamp.changedNanos / 1_000_000 <= System.currentTimeMillis() - 2000
            if (wholeFile) cacheableReads.incrementAndGet()
            val key = "${granted(Manifest.permission.ACCESS_MEDIA_LOCATION)}:$value\n$expected"
            if (wholeFile && quiet) synchronized(verified) {
                verified[key]?.takeIf { it.revision == stamp }?.let { cacheHits.incrementAndGet(); return it.matches }
            }
            val digest = MessageDigest.getInstance("SHA-256")
            hashPasses.incrementAndGet()
            var total = 0L
            asset.createInputStream().use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                if (checks.get() != generation) return false
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > MediaValidation.MAX_BYTES) return false
                digest.update(buffer, 0, count)
            }
            }
            if (checks.get() != generation) return false
            hashBytes.addAndGet(total)
            val match = digest.digest().joinToString("") { "%02x".format(it) } == expected
            // createInputStream closes its descriptor. Reopen the URI as well:
            // an atomic replacement must not inherit verification of the old fd.
            val current = resolver.openFileDescriptor(uri, "r")?.use { SourceStamp.read(it) }
            if (wholeFile && current != stamp) return false
            if (wholeFile && quiet && current != null) synchronized(verified) {
                verified[key] = Verified(current, match)
            }
            return match
        }
    }
}
