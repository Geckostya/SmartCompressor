package com.example.smart_compressor.media

import androidx.exifinterface.media.ExifInterface
import java.io.File

internal data class JpegMetadata(
    val capture: Map<String, String>,
    val position: Map<String, String>,
    val hasLocation: Boolean,
    val hasExtraTags: Boolean,
) {
    val hasDate: Boolean get() = ExifInterface.TAG_DATETIME_ORIGINAL in capture

    fun writeTo(file: File) {
        if (position.isNotEmpty() && !hasLocation || capture.isNotEmpty() && !hasDate) {
            throw MediaProblem("metadata_unsupported", "В исходнике неполная дата или геометка. Их нельзя сохранить без изменений; можно явно выключить сохранение метаданных.")
        }
        if (!hasDate && !hasLocation) return
        val exif = ExifInterface(file)
        if (hasDate) capture.forEach { (tag, value) -> exif.setAttribute(tag, value) }
        if (hasLocation) position.forEach { (tag, value) -> exif.setAttribute(tag, value) }
        exif.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
        exif.saveAttributes()
    }

    companion object {
        private val captureTags = listOf(
            ExifInterface.TAG_DATETIME_ORIGINAL,
            ExifInterface.TAG_SUBSEC_TIME_ORIGINAL,
            ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
        )
        private val positionTags = listOf(
            ExifInterface.TAG_GPS_LATITUDE,
            ExifInterface.TAG_GPS_LATITUDE_REF,
            ExifInterface.TAG_GPS_LONGITUDE,
            ExifInterface.TAG_GPS_LONGITUDE_REF,
            ExifInterface.TAG_GPS_ALTITUDE,
            ExifInterface.TAG_GPS_ALTITUDE_REF,
            ExifInterface.TAG_GPS_MAP_DATUM,
        )
        private val extraTags = listOf(
            ExifInterface.TAG_MAKE,
            ExifInterface.TAG_MODEL,
            ExifInterface.TAG_SOFTWARE,
            ExifInterface.TAG_IMAGE_DESCRIPTION,
            ExifInterface.TAG_ARTIST,
            ExifInterface.TAG_COPYRIGHT,
            ExifInterface.TAG_USER_COMMENT,
            ExifInterface.TAG_XMP,
            ExifInterface.TAG_DATETIME_DIGITIZED,
            ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
            ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
            ExifInterface.TAG_SUBSEC_TIME,
            ExifInterface.TAG_OFFSET_TIME,
            ExifInterface.TAG_GPS_DATESTAMP,
            ExifInterface.TAG_GPS_TIMESTAMP,
            ExifInterface.TAG_GPS_PROCESSING_METHOD,
            ExifInterface.TAG_GPS_SPEED,
            ExifInterface.TAG_GPS_SPEED_REF,
            ExifInterface.TAG_GPS_IMG_DIRECTION,
            ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
        )

        fun read(exif: ExifInterface): JpegMetadata {
            val capture = captureTags.readFrom(exif)
            val date = exif.getAttribute(ExifInterface.TAG_DATETIME)
            return JpegMetadata(
                capture = capture,
                position = positionTags.readFrom(exif),
                hasLocation = exif.latLong?.let { it[0] in -90.0..90.0 && it[1] in -180.0..180.0 } == true,
                // Readers may mirror DateTimeOriginal into DateTime when absent.
                hasExtraTags = (date != null && date != capture[ExifInterface.TAG_DATETIME_ORIGINAL]) ||
                    extraTags.any(exif::hasAttribute),
            )
        }

        private fun List<String>.readFrom(exif: ExifInterface): Map<String, String> =
            mapNotNull { tag -> exif.getAttribute(tag)?.let { tag to it } }.toMap()
    }
}
