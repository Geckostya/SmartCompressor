package com.example.smart_compressor.media

import android.app.PendingIntent
import android.content.ContentProviderOperation
import android.content.ContentUris
import android.content.Context
import android.content.OperationApplicationException
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.provider.MediaStore.MediaColumns

internal class OriginalTrash(private val context: Context, private val media: LocalMedia) {
    private val resolver get() = context.contentResolver

    data class Item(
        val id: String,
        val operation: String?,
        val source: Uri,
        val target: Uri,
        val sourceHash: String,
        val copy: Uri,
        val copyHash: String,
    ) {
        companion object {
            fun parse(row: Map<*, *>): Item = Item(
                row["id"] as String,
                row["operation"] as String?,
                Uri.parse(row["source"] as String),
                Uri.parse(row["target"] as? String ?: ""),
                row["sourceHash"] as String,
                Uri.parse(row["copy"] as String),
                row["copyHash"] as String,
            )
        }
    }

    private data class Row(
        val generation: Long,
        val size: Long,
        val pending: Boolean,
        val trashed: Boolean,
        val owner: String?,
        val expires: Long?,
    ) {
        fun unchanged() = arrayOf(generation.toString(), size.toString())
    }

    fun eligible(item: Item): Map<String, Any?> = outcome(item) {
        checkBeforePrompt(item)
        result(item, "eligible")
    }

    fun request(items: List<Item>): PendingIntent =
        MediaStore.createWriteRequest(resolver, items.map { it.target })

    fun apply(item: Item): Map<String, Any?> = outcome(item) {
        checkBeforePrompt(item)
        val source = row(item.target) ?: fail("source_unavailable")
        val copy = row(item.copy) ?: fail("copy_unavailable")
        if (source.pending || source.trashed) fail("source_changed")
        checkCopy(item, copy)
        if (!matches(item.target, item.sourceHash)) fail("source_changed")
        if (row(item.target) != source || row(item.copy) != copy) fail("source_changed")

        // A grant permits a write. The generation and row checks still have to
        // hold when MediaStore actually performs the operation.
        val guard = "${MediaColumns.GENERATION_MODIFIED} = ? AND ${MediaColumns.SIZE} = ? AND " +
            "${MediaColumns.IS_PENDING} = 0 AND ${MediaColumns.IS_TRASHED} = 0"
        try {
            resolver.applyBatch(MediaStore.AUTHORITY, arrayListOf(
                ContentProviderOperation.newAssertQuery(item.copy)
                    .withSelection(guard, copy.unchanged()).withExpectedCount(1).build(),
                ContentProviderOperation.newUpdate(item.target)
                    .withSelection(guard, source.unchanged())
                    .withValue(MediaColumns.IS_TRASHED, 1)
                    .withExpectedCount(1).build(),
            ))
        } catch (_: OperationApplicationException) {
            // A failed assertion does not prove what happened to the original.
            return@outcome reconcile(item)
        }
        val trashed = row(item.target)
        if (trashed?.trashed != true) return@outcome result(item, "uncertain")
        item.operation?.let { media.recordTrashConfirmation(item.id, it, trashed.expires) }
        result(item, "trashed", trashed.expires)
    }

    fun reconcile(item: Item): Map<String, Any?> = outcome(item) {
        val target = if (validPrimary(item.target)) runCatching { row(item.target) }.getOrNull() else null
        val trashMatch = if (target?.trashed == true) {
            runCatching { media.matches(item.target, item.sourceHash) }.getOrNull()
        } else null
        if (trashMatch == true) return@outcome result(item, "trashed", target?.expires)
        if (target?.trashed != true &&
            sourceUri(context, item.source, item.target.pathSegments.getOrNull(1)) == item.target &&
            matches(item.source, item.sourceHash)) {
            return@outcome result(item, "kept")
        }
        val confirmation = item.operation?.let { media.readTrashConfirmation(item.id, it) }
        if (confirmation != null && target?.trashed != false && trashMatch != false) {
            result(item, "trashed", confirmation.expires)
        } else result(item, "uncertain")
    }

    private fun checkBeforePrompt(item: Item) {
        if (Build.VERSION.SDK_INT < 30) fail("trash_android_version")
        if (!validPrimary(item.target) || !validPrimary(item.copy) ||
            item.target.lastPathSegment == item.copy.lastPathSegment) fail("unsupported_source")
        if (sourceUri(context, item.source, item.target.pathSegments[1]) != item.target) {
            fail("source_changed")
        }
        checkCopy(item, row(item.copy))
        if (!matches(item.source, item.sourceHash)) fail("source_changed")
    }

    private fun checkCopy(item: Item, copy: Row?) {
        if (copy == null || copy.owner != context.packageName || copy.pending || copy.trashed ||
            !matches(item.copy, item.copyHash)) fail("copy_unavailable")
    }

    private fun matches(uri: Uri, hash: String): Boolean =
        runCatching { media.matches(uri, hash) }.getOrDefault(false)

    private fun row(uri: Uri): Row? {
        val columns = arrayOf(
            MediaColumns.GENERATION_MODIFIED, MediaColumns.SIZE, MediaColumns.IS_PENDING,
            MediaColumns.IS_TRASHED, MediaColumns.OWNER_PACKAGE_NAME, MediaColumns.DATE_EXPIRES,
        )
        val options = Bundle().apply { putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE) }
        return try {
            resolver.query(uri, columns, options, null)?.use {
                if (!it.moveToFirst() || it.count != 1 || it.isNull(0) || it.isNull(1)) null
                else Row(
                    it.getLong(0), it.getLong(1), it.getInt(2) != 0, it.getInt(3) != 0,
                    it.getString(4), if (it.isNull(5)) null else it.getLong(5),
                )
            }
        } catch (_: SecurityException) {
            null
        }
    }

    private fun result(item: Item, state: String, expires: Long? = null): Map<String, Any?> =
        mapOf("id" to item.id, "state" to state, "expires" to expires)

    private fun outcome(item: Item, action: () -> Map<String, Any?>): Map<String, Any?> {
        return try {
            action()
        } catch (error: MediaProblem) {
            mapOf("id" to item.id, "state" to "blocked", "reason" to error.code)
        } catch (_: Exception) {
            mapOf("id" to item.id, "state" to "uncertain")
        }
    }

    private fun fail(code: String): Nothing = throw MediaProblem(code, code)

    companion object {
        fun sourceUri(context: Context, source: Uri, kind: String?): Uri? {
            if (Build.VERSION.SDK_INT < 30 || source.scheme != "content" ||
                (kind != "images" && kind != "video")) return null
            val mapped = when (source.authority) {
                MediaStore.AUTHORITY -> source
                "com.android.externalstorage.documents", "com.android.providers.media.documents" ->
                    runCatching { MediaStore.getMediaUri(context, source) }.getOrNull()
                else -> null
            } ?: return null
            if (mapped.authority != MediaStore.AUTHORITY || mapped.query != null ||
                mapped.fragment != null) return null
            val path = mapped.pathSegments
            if (path.firstOrNull() != MediaStore.VOLUME_EXTERNAL_PRIMARY ||
                (path.size != 3 || path[1] != "file") &&
                (path.size != 4 || path[1] != kind || path[2] != "media")) return null
            val id = mapped.lastPathSegment?.toLongOrNull()?.takeIf { it > 0 } ?: return null
            val collection = if (kind == "images") {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
                MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            }
            return ContentUris.withAppendedId(collection, id)
        }

        private fun validPrimary(uri: Uri): Boolean {
            val path = uri.pathSegments
            return uri.scheme == "content" && uri.authority == MediaStore.AUTHORITY &&
                uri.query == null && uri.fragment == null && path.size == 4 &&
                path[0] == MediaStore.VOLUME_EXTERNAL_PRIMARY && path[1] in setOf("images", "video") &&
                path[2] == "media" && (path[3].toLongOrNull() ?: 0) > 0
        }
    }
}
