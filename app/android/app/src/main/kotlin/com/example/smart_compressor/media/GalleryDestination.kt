package com.example.smart_compressor.media

import android.content.Context
import android.os.storage.StorageManager
import android.provider.MediaStore
import java.util.Locale

internal data class GalleryDestination(val volume: String, val parent: String, val album: String) {
    val relative: String get() = "$parent/$album/"

    fun requireAvailable(context: Context) {
        if (volume !in MediaStore.getExternalVolumeNames(context)) {
            throw MediaProblem(
                "destination_unavailable",
                "Накопитель выбранного альбома недоступен. Подключите его и повторите.",
            )
        }
    }

    companion object {
        fun parse(value: Map<*, *>?, mime: String): GalleryDestination {
            val parents = when (mime) {
                "image/jpeg" -> setOf("Pictures", "DCIM")
                "video/mp4" -> setOf("Movies", "DCIM")
                else -> throw MediaProblem("invalid_destination", "Недопустимый тип назначения")
            }
            if (value == null) {
                return GalleryDestination(
                    MediaStore.VOLUME_EXTERNAL_PRIMARY,
                    if (mime == "image/jpeg") "Pictures" else "Movies",
                    "SmartCompressor",
                )
            }
            val volume = value["volume"] as? String
            val parent = value["parent"] as? String
            val album = value["album"] as? String
            if (value["kind"] != "gallery" || volume == null || parent == null || parent !in parents || album == null ||
                !volume.matches(Regex("[a-z0-9][a-z0-9_-]{0,79}")) || volume in setOf("internal", "external") ||
                album.length !in 1..80 || album != album.trim() || album.startsWith(".") || album.endsWith(".") ||
                album.any { it.code < 32 || it.code == 127 || it in "<>:\"/\\|?*" }) {
                throw MediaProblem("invalid_destination", "Недопустимый альбом. Выберите место сохранения заново.")
            }
            return GalleryDestination(volume, requireNotNull(parent), album)
        }

        fun volumes(context: Context): List<Map<String, String>> {
            val descriptions = context.getSystemService(StorageManager::class.java).storageVolumes
                .mapNotNull { storage ->
                    val name = if (storage.isPrimary) MediaStore.VOLUME_EXTERNAL_PRIMARY
                        else storage.uuid?.lowercase(Locale.ROOT)
                    name?.let { it to storage.getDescription(context) }
                }.toMap()
            return MediaStore.getExternalVolumeNames(context)
                .sortedBy { if (it == MediaStore.VOLUME_EXTERNAL_PRIMARY) "" else it }
                .map { name ->
                    mapOf("id" to name, "name" to
                        if (name == MediaStore.VOLUME_EXTERNAL_PRIMARY) "Устройство"
                        else descriptions[name] ?: "Накопитель $name")
                }
        }
    }
}
