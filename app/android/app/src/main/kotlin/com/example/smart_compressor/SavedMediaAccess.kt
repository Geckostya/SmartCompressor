package com.example.smart_compressor

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.Manifest
import android.content.pm.PackageManager

/** Bounded read-only availability check. No full-file copy/hash or permission prompt.
 * A missing row can mean partial access (including Android 14), never deletion. */
internal object SavedMediaAccess {
    fun inspect(context: Context, rows: List<Map<String, Any?>>): List<Map<String, Any?>> {
        require(rows.size <= 20)
        return rows.map { row ->
            val uri = row["uri"] as? String
            val expected = (row["bytes"] as? Number)?.toLong()
            val result = try {
                require(uri != null && Uri.parse(uri).scheme == "content")
                val target = Uri.parse(uri)
                var notTrashed = false
                if (Build.VERSION.SDK_INT >= 30 && target.authority == MediaStore.AUTHORITY) {
                    val query = Bundle().apply { putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE) }
                    context.contentResolver.query(target, arrayOf(MediaStore.MediaColumns.IS_TRASHED), query, null)?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            if (cursor.getInt(0) != 0) return@map mapOf("uri" to uri, "state" to "trashed")
                            notTrashed = true
                        }
                    }
                }
                val view = if (Build.VERSION.SDK_INT >= 29 && target.authority == MediaStore.AUTHORITY &&
                    context.checkSelfPermission(Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED
                ) MediaStore.setRequireOriginal(target) else target
                context.contentResolver.openFileDescriptor(view, "r")?.use { fd ->
                    val length = fd.statSize
                    // Trash/restore may change an inode's ctime without changing
                    // content. Full SHA verification remains in viewer/trash.
                    mapOf("state" to if (expected != null && length >= 0 && expected != length) "changed" else "available",
                        "notTrashed" to notTrashed)
                } ?: mapOf("state" to "unavailable")
            } catch (_: Exception) { mapOf("state" to "unavailable") }
            result + mapOf("uri" to uri)
        }
    }
}
