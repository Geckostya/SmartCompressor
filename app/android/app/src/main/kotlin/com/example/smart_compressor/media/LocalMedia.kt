package com.example.smart_compressor.media

import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.StatFs
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.AtomicFile
import android.util.Size
import org.json.JSONObject
import androidx.core.content.FileProvider
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.transformer.EncoderUtil
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import com.example.smart_compressor.media.codec.CompressionConfig
import com.example.smart_compressor.media.codec.CompressionEngine
import com.example.smart_compressor.media.codec.HdrInputRequiresChoice
import com.example.smart_compressor.media.codec.ImageConfig
import com.example.smart_compressor.media.codec.ImageEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest

private const val WORKSPACE_RESERVE_BYTES = 16L * 1024 * 1024
private const val PHOTO_PREVIEW_EDGE = 768

internal class LocalMedia(
    private val context: Context,
    private val progress: (Map<String, Any?>) -> Unit,
) {
    private val resolver: ContentResolver get() = context.contentResolver
    private val publicationLock = Any()
    private val thumbnails = SelectionThumbnail()
    private val image = ImageEngine(context)
    private val video = CompressionEngine(context, progress)
    val root = File(context.filesDir, "smartcompressor")
    private val sources = SourceAccess(context, root)
    private fun originalMetadataAccess(uri: Uri): Boolean = Build.VERSION.SDK_INT < 29 ||
        uri.authority == "${context.packageName}.media" ||
        context.checkSelfPermission(android.Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED

    private fun sourceFile(id: String): File {
        val copied = File(folder(id), "original")
        return if (copied.isFile) copied else if (sources.hasRecipe(id)) sources.file(id)
        else throw unavailableSource()
    }

    private fun sourceFileIfPresent(id: String): File? = try {
        sourceFile(id)
    } catch (failure: MediaProblem) {
        if (failure.code != "source_missing") throw failure
        null
    } catch (_: java.io.FileNotFoundException) {
        null
    }

    fun closeSources() = sources.close()
    fun closeSource(id: String) = sources.close(id)
    fun sourceKeys(id: String): Set<String> = if (sources.hasRecipe(id)) sources.keys(id)
        else File(folder(id), "original-source").takeIf { it.isFile }?.readText()
            ?.let { setOf("uri:$it") }.orEmpty()
    fun uriKeys(uri: Uri): Set<String> {
        val stamp = runCatching { resolver.openFileDescriptor(uri, "r")?.use { SourceStamp.read(it) } }.getOrNull()
        return setOf("uri:$uri") + stamp?.let { setOf("file:${it.key}") }.orEmpty()
    }

    /** Selection is metadata-only. No whole-file copy, SHA or sample walks. */
    fun prepareMetadata(id: String, uri: Uri): Map<String, Any?> {
        val timings = MediaTimings()
        val owned = File(folder(id), "original")
        if (owned.isFile) {
            // A crash may have committed an explicitly requested snapshot before
            // its Dart journal update. Review that snapshot, not a newer URI.
            val details = timings.measure("metadata") { MediaValidation.inspect(owned, decodeSamples = false, metadataOnly = true) }
            val plan = if (details.mime == "video/mp4") timings.measure("metadata") { video.plannedVideoBitrates(owned.path) } else null
            return details.describe() + mapOf("bytes" to owned.length(), "usesWorkingCopy" to true,
                "sourcePreviewUri" to FileProvider.getUriForFile(context, "${context.packageName}.media", owned).toString(),
                "requiresWorkingCopy" to false, "plannedVideoKbps" to plan, "timings" to timings.report())
        }
        val selected = timings.measure("metadata") { selection(uri) }
        return try {
            sources.probe(uri) { probe ->
                val details = timings.measure("metadata") {
                    MediaValidation.inspect(probe.file, decodeSamples = false, metadataOnly = true)
                }
                val planned = if (details.mime == "video/mp4") timings.measure("metadata") {
                    video.plannedVideoBitrates(probe.file.path)
                } else null
                sources.record(id, uri, probe.stamp?.signature, probe.direct)
                details.describe() + mapOf(
                    "bytes" to probe.stamp?.bytes, "sourceKey" to probe.stamp?.key,
                    "sourceRevision" to probe.stamp?.signature, "requiresWorkingCopy" to false,
                    "plannedVideoKbps" to planned, "timings" to timings.report(),
                )
            }
        } catch (failure: MediaProblem) {
            if (failure.code != "working_copy_required") throw failure
            sources.record(id, uri, null, false)
            selected + mapOf("requiresWorkingCopy" to true, "timings" to timings.report())
        }
    }

    /** Invoked only after launch consent, or an explicit per-file copy action. */
    fun prepareUse(id: String, copy: Boolean, preserveMetadata: Boolean = false, cancelled: () -> Boolean): Map<String, Any?> {
        if (preserveMetadata && sources.hasRecipe(id) && !originalMetadataAccess(sources.uri(id))) {
            throw MediaProblem("metadata_access", "Android может скрывать геометку. Разрешите доступ к местоположению медиа или явно выключите сохранение даты и GPS для этого типа файлов.")
        }
        val timings = MediaTimings()
        if (copy && sources.hasRecipe(id) && !File(folder(id), "original").isFile) {
            // Validate the selected descriptor revision before starting a copy.
            // Non-seekable sources have a separate explicit-copy review path.
            runCatching { sources.check(id) }.getOrElse {
                if (it !is MediaProblem || it.code != "working_copy_required") throw it
            }
            val direct = runCatching { sources.file(id) }.isSuccess
            val result = stage(id, sources.uri(id), null, makeThumbnail = false, cancelled = cancelled)
            if (direct) try { sources.check(id) } catch (failure: Throwable) {
                File(folder(id), "original").delete()
                File(folder(id), "original-source").delete()
                throw failure
            }
            sources.close(id)
            return result + mapOf("sourceMode" to "copy", "usesWorkingCopy" to true,
                "sourcePreviewUri" to FileProvider.getUriForFile(context, "${context.packageName}.media", File(folder(id), "original")).toString())
        }
        val input = sourceFile(id)
        val hash = timings.measure("sha") { input.digest(cancelled) }
        val details = timings.measure("validation") {
            MediaValidation.inspect(input, decodeSamples = false, countFrames = true,
                checkAudioTiming = true, timings = timings)
        }
        if (sources.hasRecipe(id) && !File(folder(id), "original").isFile) sources.check(id)
        if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
        return details.describe() + mapOf(
            "bytes" to input.length(), "sha256" to hash,
            "sourceMode" to if (File(folder(id), "original").isFile) "copy" else "direct",
            "usesWorkingCopy" to File(folder(id), "original").isFile,
            "sourcePreviewUri" to File(folder(id), "original").takeIf { it.isFile }?.let {
                FileProvider.getUriForFile(context, "${context.packageName}.media", it).toString()
            },
            "trashSource" to if (sources.hasRecipe(id)) OriginalTrash.sourceUri(context, sources.uri(id),
                if (details.mime == "image/jpeg") "images" else "video")?.toString()
                else File(folder(id), "original-source").takeIf { it.isFile }?.readText(),
            "timings" to timings.report(),
        )
    }

    fun selection(uri: Uri): Map<String, Any?> {
        val values = resolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null,
        )?.use { cursor ->
            if (!cursor.moveToFirst()) null
            else (cursor.getString(0) to if (cursor.isNull(1)) null else cursor.getLong(1))
        }
        return mapOf(
            "uri" to uri.toString(), "name" to (values?.first ?: "Медиафайл"),
            "bytes" to values?.second, "mime" to jobMime(resolver.getType(uri)),
            "modified" to runCatching {
                resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATE_MODIFIED), null, null, null)?.use {
                    if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else null
                }
            }.getOrNull(),
        )
    }

    fun stage(id: String, uri: Uri, expectedDigest: String?, makeThumbnail: Boolean = true, cancelled: () -> Boolean): Map<String, Any?> {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        val timings = MediaTimings()
        val folder = folder(id)
        val input = File(folder, "original")
        val partial = File(folder, "original.partial")
        val sourceRecord = File(folder, "original-source")
        if (expectedDigest == null && input.isFile) {
            val details = timings.measure("validation") { MediaValidation.inspect(input, report = makeThumbnail, timings = timings) }
            val digest = timings.measure("sha") { input.digest() }
            if (makeThumbnail) timings.measure("thumbnail") { thumbnails.prepare(folder, digest, details) }
            return details.describe() + mapOf(
                "bytes" to input.length(), "sha256" to digest,
                "trashSource" to sourceRecord.takeIf { it.isFile }?.readText(),
                "timings" to timings.report(),
            )
        }
        val selection = timings.measure("metadata") { readSource { selection(uri) } }
        val kind = when (selection["mime"]) {
            "image/jpeg" -> "images"
            "video/mp4" -> "video"
            else -> null
        }
        val trashSource = if (expectedDigest == null) OriginalTrash.sourceUri(context, uri, kind) else null
        val knownBytes = selection["bytes"] as? Long
        requireSpace(knownBytes?.coerceAtLeast(0) ?: 0)
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            val view = if (Build.VERSION.SDK_INT >= 29 && uri.authority == MediaStore.AUTHORITY &&
                context.checkSelfPermission(android.Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED
            ) MediaStore.setRequireOriginal(uri) else uri
            val stream = readSource { resolver.openInputStream(view) } ?: throw unavailableSource()
            timings.measure("copySha") { stream.use { source ->
                partial.outputStream().use { sink ->
                    transfer(source, sink, digest, document = true, cancelled = cancelled)
                    sink.fd.sync()
                }
            } }
            val hash = digest.hex()
            if (expectedDigest != null && hash != expectedDigest) {
                throw MediaProblem("source_mismatch", "Байты выбранного файла отличаются от исходника задания.")
            }
            val details = timings.measure("validation") { MediaValidation.inspect(partial, report = makeThumbnail, timings = timings) }
            if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
            val confirmedSource = trashSource?.takeIf {
                OriginalTrash.sourceUri(context, uri, kind) == it
            }?.toString()
            // The input rename is the commit point. Its source mapping must already be durable.
            if (confirmedSource != null) {
                sourceRecord.outputStream().use {
                    it.write(confirmedSource.toByteArray(Charsets.UTF_8))
                    it.fd.sync()
                }
            } else if (expectedDigest == null && sourceRecord.exists() && !sourceRecord.delete()) {
                throw MediaProblem("cleanup_failed", "Не удалось очистить данные о прежнем исходнике")
            }
            writeMarker(AtomicFile(File(folder, "source-original-access")),
                if (originalMetadataAccess(uri)) "original" else "possibly-redacted")
            Files.move(partial.toPath(), input.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            if (makeThumbnail) timings.measure("thumbnail") { thumbnails.prepare(folder, hash, details) }
            return details.describe() + mapOf(
                "bytes" to input.length(), "sha256" to hash,
                "trashSource" to confirmedSource,
                "timings" to timings.report(),
            )
        } finally {
            partial.delete()
        }
    }

    fun selectionThumbnail(id: String, sourceDigest: String): ByteArray? {
        requireIdentifier(id)
        return thumbnails.read(File(root, "media/$id"), sourceDigest)
    }

    fun refreshSelectionThumbnail(id: String, sourceDigest: String): ByteArray? {
        requireIdentifier(id)
        val dir = File(root, "media/$id")
        val input = sourceFileIfPresent(id) ?: return null
        if (!input.isFile || input.digest() != sourceDigest) return null
        val details = MediaValidation.inspect(input, decodeSamples = false)
        if (!thumbnails.prepare(dir, sourceDigest, details, force = true)) return null
        return thumbnails.read(dir, sourceDigest)
    }

    fun checkLocalVideo(id: String, conversion: String? = null) {
        val source = try {
            MediaValidation.inspect(sourceFile(id), decodeSamples = false, metadataOnly = true)
        } catch (_: MediaProblem) {
            // Encoding checks the staged digest and exposes the source recovery action.
            return
        } finally {
            sources.close(id)
        }
        if (source.mime == "video/mp4") requireLocalVideo(source, conversion)
    }

    private fun requireLocalVideo(source: MediaDetails, conversion: String?) {
        if (source.pixelAspect != 1f && source.mp4PixelAspect == null) {
            throw MediaProblem(
                "local_video_aspect_unsupported",
                "Телефон не может сохранить пропорции этого видео. Выберите сжатие на ПК.",
            )
        }
        val color = source.videoColor
        if (source.colorConversion != conversion) {
            throw MediaProblem("local_video_color_unsupported",
                "Для этого видео нужно подтвердить преобразование цвета в параметрах запуска. Исходник сохранён.")
        }
        if (conversion == "full-to-limited" &&
            (color?.space !in setOf(C.COLOR_SPACE_BT709, C.COLOR_SPACE_BT601) || color?.transfer != C.COLOR_TRANSFER_SDR ||
                !source.hasConsistentVideoColor)
        ) {
            throw MediaProblem("local_video_color_unsupported",
                "Не удалось подтвердить цветовой стандарт для преобразования полного диапазона. Исходник сохранён.")
        }
        val exact = source.avcColorInfo
        // Unknown/mismatched ISO primaries and matrix cannot be made safe by
        // flattening them into Media3's BT.601 or defaulting to BT.709.
        if (conversion != "bt709-defaults" && (color != null && color.standard !in setOf(0, MediaFormat.COLOR_STANDARD_BT709,
                MediaFormat.COLOR_STANDARD_BT601_PAL, MediaFormat.COLOR_STANDARD_BT601_NTSC, MediaFormat.COLOR_STANDARD_BT2020) ||
            exact != null && (exact.primaries != 2 && exact.androidStandard == 0 ||
                exact.transfer !in setOf(1, 2, 6)) ||
            color?.space == C.COLOR_SPACE_BT601 && color.standard !in setOf(MediaFormat.COLOR_STANDARD_BT601_PAL, MediaFormat.COLOR_STANDARD_BT601_NTSC))
        ) {
            throw MediaProblem(
                "local_video_color_unsupported",
                "Телефон не может сохранить цветовой стандарт этого видео. Выберите сжатие на ПК.",
            )
        }
        val width = source.displayWidth
        val height = source.displayHeight
        val mime = MediaFormat.MIMETYPE_VIDEO_AVC
        if (!supportsEncoder(source, mime) && automaticVideoCodec(source, conversion) == mime) {
            throw MediaProblem(
                "local_video_size_unsupported",
                "Кодер телефона не поддерживает размер ${width}×${height}. Выберите сжатие на ПК.",
            )
        }
    }

    private fun supportsEncoder(source: MediaDetails, mime: String, hardwareOnly: Boolean = false): Boolean {
        val width = source.displayWidth
        val height = source.displayHeight
        // Media3 configures an encoder in landscape and writes display rotation.
        val requested = Size(maxOf(width, height), minOf(width, height))
        return EncoderUtil.getSupportedEncoders(mime).any { codec ->
            (!hardwareOnly || EncoderUtil.isHardwareAccelerated(codec, mime)) &&
                MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface in codec.getCapabilitiesForType(mime).colorFormats &&
                EncoderUtil.getSupportedResolution(codec, mime, requested.width, requested.height) == requested
        }
    }

    private fun mayUseHevc(source: MediaDetails, conversion: String?): Boolean =
        conversion == null && source.container?.iso == true &&
            source.videoCodec == MediaFormat.MIMETYPE_VIDEO_HEVC && source.bitDepth == 8 &&
            source.videoColor?.space == C.COLOR_SPACE_BT709 &&
            source.videoColor.transfer == C.COLOR_TRANSFER_SDR &&
            source.videoColor.range == C.COLOR_RANGE_LIMITED && source.hasConsistentVideoColor

    private fun automaticVideoCodec(source: MediaDetails, conversion: String?): String =
        if (mayUseHevc(source, conversion) && supportsEncoder(source, MediaFormat.MIMETYPE_VIDEO_HEVC, hardwareOnly = true)) {
            MediaFormat.MIMETYPE_VIDEO_HEVC
        } else MediaFormat.MIMETYPE_VIDEO_AVC

    suspend fun encode(
        id: String,
        attempt: String,
        originalDigest: String,
        keepPhotoMetadata: Boolean,
        compact: Boolean,
        keepVideoMetadata: Boolean = false,
        conversion: String? = null,
        cancelled: () -> Boolean,
    ): Map<String, Any?> {
        requireIdentifier(attempt)
        val folder = folder(id)
        progress(mapOf("id" to attempt, "phase" to "validating_input"))
        val input = withContext(Dispatchers.IO) { sourceFile(id) }
        val source = withContext(Dispatchers.IO) {
            if (!input.isFile || input.digest(cancelled) != originalDigest) {
                throw MediaProblem("source_changed", "Рабочая копия исходника изменилась")
            }
            requireSpace(input.length())
            MediaValidation.inspect(input, decodeSamples = false, countFrames = true, checkAudioTiming = true).also {
                if (it.mime == "video/mp4") requireLocalVideo(it, conversion)
            }
        }
        val name = "result-$attempt"
        if (keepPhotoMetadata || keepVideoMetadata) {
            val copied = File(folder, "original").isFile
            val confirmed = if (copied) readMarker(AtomicFile(File(folder, "source-original-access"))) == "original"
                else sources.hasRecipe(id) && originalMetadataAccess(sources.uri(id))
            if (!confirmed) {
                sources.close(id)
                throw MediaProblem("metadata_access", "Не подтверждён доступ к исходным геометкам этой рабочей копии. Выберите исходник заново с доступом к GPS или явно отключите сохранение метаданных.")
            }
        }
        val output = File(folder, "$name.${source.extension}")
        if (output.exists()) throw MediaProblem("attempt_exists", "Попытка уже содержит выходной файл")
        PublicationJournal(folder).fresh(attempt)
        var retain = false
        var codecBackend: Map<String, Any?> = emptyMap()
        var outputCodec = if (source.container != null) automaticVideoCodec(source, conversion)
            else MediaFormat.MIMETYPE_VIDEO_AVC
        var avcFallback = false
        val capture = if (source.mime == "video/mp4" && keepVideoMetadata) withContext(Dispatchers.IO) {
            try {
                MediaValidation.capture(input, source).also {
                    if ((source.videoHasDate && !it.hasDate) ||
                        (source.videoHasLocation && !it.hasLocation)) {
                        throw IllegalArgumentException("Unrecognized capture fields")
                    }
                }
            } catch (_: Exception) {
                sources.close(id)
                throw MediaProblem("metadata_unsupported", "Не удалось безопасно прочитать дату или GPS видео. Исходник сохранён. Для этого файла можно явно отключить сохранение метаданных.")
            }
        } else null
        try {
            if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
            if (source.mime == "image/jpeg") {
                withContext(Dispatchers.IO) {
                    image.compress(input.path, ImageConfig.fromMap(mapOf(
                        "format" to "jpeg", "quality" to if (compact) 65 else 82,
                        "keepOriginalIfLarger" to false,
                    )), folder.path, name)
                    if (keepPhotoMetadata) try { source.jpegMetadata!!.writeTo(output) }
                    catch (failure: MediaProblem) { throw failure }
                    catch (_: Exception) { throw MediaProblem("metadata_unsupported", "Не удалось перенести дату или GPS JPEG. Исходник сохранён; можно явно выключить сохранение метаданных.") }
                }
            }
            suspend fun encodeVideo(software: Boolean, codecToneMapping: Boolean = false) {
                progress(mapOf("id" to attempt, "phase" to "encoding", "software" to software))
                codecBackend = video.compress(attempt, input.path, CompressionConfig.fromMap(mapOf(
                    "codec" to (if (outputCodec == MediaFormat.MIMETYPE_VIDEO_HEVC) "h265" else "h264"),
                    "qualityPercent" to if (compact) 38 else 65,
                    "keepOriginalIfLarger" to false,
                )), folder.path, name,
                    if (conversion == "bt709-defaults") ColorInfo.SDR_BT709_LIMITED else source.videoColor?.takeIf {
                        conversion != "hdr-to-sdr" &&
                            (conversion == "full-to-limited" || !source.hasConsistentVideoColor || software || it.space == C.COLOR_SPACE_BT601)
                    }?.let {
                        ColorInfo.Builder().setColorSpace(it.space)
                            .setColorRange(if (conversion == "full-to-limited") C.COLOR_RANGE_LIMITED else it.range)
                            .setColorTransfer(it.transfer).build()
                    },
                    encoderColorStandard = source.videoColor?.standard?.takeIf {
                        it == MediaFormat.COLOR_STANDARD_BT601_NTSC && source.hasConsistentVideoColor
                    },
                    hdrMode = when {
                        codecToneMapping -> Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_MEDIACODEC
                        conversion == "hdr-to-sdr" -> Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL
                        else -> Composition.HDR_MODE_KEEP_HDR
                    },
                    preferSoftwareDecoder = conversion == "full-to-limited",
                    forceSoftware = software,
                    preserveSourcePixels = source.mp4PixelAspect != null && source.pixelAspect != 1f,
                )
            }
            suspend fun checkedOutput(): MediaDetails = withContext(Dispatchers.IO) {
                progress(mapOf("id" to attempt, "phase" to "validating_output"))
                if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
                if (source.mime == "video/mp4") try {
                    val rotation = com.example.smart_compressor.media.codec.MediaProbe.videoInfo(output.path)["rotation"] as Int
                    val aspect = source.mp4PixelAspect?.takeIf { source.pixelAspect != 1f }
                        ?.rotated((rotation - source.rotation) % 180 != 0)
                    val ntsc = source.avcColorInfo?.takeIf {
                        source.hasConsistentVideoColor && it.androidStandard == MediaFormat.COLOR_STANDARD_BT601_NTSC
                    }?.copy(fullRange = false)
                    Mp4CaptureMetadata.apply(output, capture, aspect, ntsc)
                } catch (_: IllegalArgumentException) {
                    throw MediaProblem("metadata_changed", "Дата или GPS не прошли проверку в копии. Непроверенный результат не сохранён; исходник не изменён.")
                }
                MediaValidation.inspect(output, countFrames = true, checkAudioTiming = true).also {
                    MediaValidation.compare(source, it, keepPhotoMetadata, conversion, outputCodec)
                    if (conversion == "full-to-limited") VideoLuma.verifyRangeConversion(input, output, source, it, cancelled)
                }
            }
            var softwareFallback = false
            val result = if (source.mime == "video/mp4") {
                try {
                    encodeVideo(false)
                    checkedOutput()
                } catch (failure: Exception) {
                    val export = generateSequence<Throwable>(failure) { it.cause }
                        .take(16).filterIsInstance<ExportException>().firstOrNull()
                    val retryEncoder = (failure as? MediaProblem)?.code == "video_color_changed" ||
                        export?.errorCode in setOf(
                            ExportException.ERROR_CODE_ENCODER_INIT_FAILED,
                            ExportException.ERROR_CODE_ENCODING_FAILED,
                            ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED,
                        )
                    val retryToneMapping = conversion == "hdr-to-sdr" && Build.VERSION.SDK_INT >= 31 &&
                        export?.errorCode in setOf(
                            ExportException.ERROR_CODE_DECODER_INIT_FAILED,
                            ExportException.ERROR_CODE_DECODING_FAILED,
                            ExportException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
                            ExportException.ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED,
                        )
                    val retryAvc = outputCodec == MediaFormat.MIMETYPE_VIDEO_HEVC &&
                        (retryEncoder || failure is MediaProblem && failure.code in setOf(
                            "unsupported_media", "invalid_media", "video_frame_loss",
                        ))
                    if ((!retryEncoder && !retryToneMapping && !retryAvc) || cancelled()) throw failure
                    withContext(Dispatchers.IO) {
                        if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
                        if (output.exists() && !output.delete()) throw MediaProblem("cleanup_failed", "Не удалось удалить неподтверждённую рабочую копию")
                        if (!input.isFile || input.digest() != originalDigest) {
                            throw MediaProblem("source_changed", "Рабочая копия исходника изменилась")
                        }
                        requireSpace(input.length())
                    }
                    if (retryAvc) {
                        outputCodec = MediaFormat.MIMETYPE_VIDEO_AVC
                        avcFallback = true
                    }
                    softwareFallback = retryEncoder && !retryAvc
                    encodeVideo(softwareFallback, codecToneMapping = retryToneMapping)
                    checkedOutput()
                }
            } else checkedOutput()
            return withContext(Dispatchers.IO) {
                if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
                val bytes = output.length()
                if (sources.hasRecipe(id) && !File(folder, "original").isFile) {
                    sources.check(id)
                    if (input.digest(cancelled) != originalDigest) {
                        throw MediaProblem("source_changed", "Исходник изменился во время сжатия. Непроверенная копия не сохранена.")
                    }
                }
                FileSync.sync(output)
                val verified = result.describe() + mapOf(
                    "bytes" to bytes, "smaller" to (bytes < input.length()), "sha256" to output.digest(),
                    "sourceMedia" to source.report(),
                    "softwareFallback" to softwareFallback, "avcFallback" to avcFallback, "colorConversion" to conversion,
                    "codecBackend" to codecBackend.filterKeys { it in setOf("videoEncoder", "videoDecoder", "encoderHardwareAccelerated") },
                    "captureMetadataVerified" to true,
                )
                if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
                retain = true
                verified
            }
        } catch (error: Exception) {
            if (generateSequence<Throwable>(error) { it.cause }.take(16).any { it is HdrInputRequiresChoice }) {
                throw MediaProblem("unsupported_media", "HDR требует отдельного режима и явного выбора потерь. Неявное HDR→SDR не выполняется; исходник сохранён.")
            }
            if (conversion == "hdr-to-sdr" && !cancelled()) {
                val export = generateSequence<Throwable>(error) { it.cause }
                    .take(16).filterIsInstance<ExportException>().firstOrNull()
                if (export != null && export.errorCode != ExportException.ERROR_CODE_MUXING_FAILED) {
                    android.util.Log.w("SmartCompressor", "HDR tone mapping failed (codec/effect code ${export.errorCode})", export)
                    throw MediaProblem("hdr_conversion_unavailable",
                        "Не удалось преобразовать HDR в SDR средствами устройства. Исходник сохранён.")
                }
            }
            // The platform muxer can lose the native errno when forwarding the failure.
            val muxerFailed = generateSequence<Throwable>(error) { it.cause }.take(16).any {
                it is ExportException && it.errorCode == ExportException.ERROR_CODE_MUXING_FAILED
            }
            if (muxerFailed && runCatching { availableWorkspaceBytes() }.getOrDefault(Long.MAX_VALUE) < WORKSPACE_RESERVE_BYTES) {
                throw MediaProblem("no_space", "На телефоне мало места. Освободите место и повторите.")
            }
            throw error
        } finally {
            if (!retain) output.delete()
            sources.close(id)
        }
    }

    fun cancel(attempt: String) = video.cancel(attempt)

    fun remotePaths(
        id: String,
        attempt: String,
        sourceDigest: String,
        bytes: Long? = null,
        resultDigest: String? = null,
    ): Map<String, Any> {
        requireIdentifier(attempt)
        val dir = folder(id)
        val original = sourceFile(id)
        if (!original.isFile || original.digest() != sourceDigest) {
            throw MediaProblem("source_changed", "Рабочая копия исходника изменилась")
        }
        val scratch = File(dir, "incoming-$attempt.part")
        val hasResult = listOf("jpg", "mp4").any { File(dir, "result-$attempt.$it").isFile }
        if (!hasResult) PublicationJournal(dir).fresh(attempt)
        var completeScratch = false
        if (bytes != null && !hasResult) {
            require(bytes in 1..MediaValidation.MAX_BYTES)
            completeScratch = scratch.isFile && scratch.length() == bytes &&
                resultDigest != null && scratch.digest() == resultDigest
            if (!completeScratch) {
                if (scratch.exists() && !scratch.delete()) {
                    throw MediaProblem("cleanup_failed", "Не удалось очистить неполученный результат")
                }
                requireSpace(bytes)
            }
        }
        return mapOf(
            "source" to original.path, "scratch" to scratch.path,
            "hasResult" to (hasResult || completeScratch),
        )
    }

    fun verifyReturn(
        id: String,
        attempt: String,
        sourceDigest: String,
        resultDigest: String,
        bytes: Long,
    ): Map<String, Any?> {
        val paths = remotePaths(id, attempt, sourceDigest)
        val original = File(paths.getValue("source") as String)
        val source = MediaValidation.inspect(original, decodeSamples = false, checkAudioTiming = true, report = true)
        val output = File(folder(id), "result-$attempt.${source.extension}")
        val scratch = File(paths.getValue("scratch") as String)
        val candidate = if (output.isFile) output else scratch
        if (!candidate.isFile || candidate.length() != bytes || candidate.digest() != resultDigest) {
            throw MediaProblem("output_changed", "Полученная копия не совпала с данными компьютера")
        }
        val result = MediaValidation.inspect(candidate, checkAudioTiming = true, report = true)
        try {
            MediaValidation.compare(source, result, false)
            if (source.mime == "video/mp4") {
                val metadata = Mp4CaptureMetadata.read(candidate)
                if (metadata.hasDate || metadata.hasLocation) {
                    throw MediaProblem("metadata_changed", "ПК не удалил дату или GPS видео. Непроверенная копия не сохранена.")
                }
            }
            if (sources.hasRecipe(id) && !File(folder(id), "original").isFile) {
                sources.check(id)
                if (original.digest() != sourceDigest) throw MediaProblem("source_changed", "Исходник изменился во время проверки ответа ПК")
            }
        } catch (failure: MediaProblem) {
            if (candidate == scratch) scratch.delete()
            throw failure
        }
        if (candidate == scratch && !scratch.renameTo(output)) {
            throw MediaProblem("storage_unavailable", "Не удалось сохранить проверенную копию")
        }
        return result.describe() + mapOf(
            "bytes" to bytes, "smaller" to (bytes < original.length()), "sha256" to resultDigest,
            "sourceMedia" to source.report(),
            "captureMetadataVerified" to true,
        )
    }

    fun preview(id: String, attempt: String): String {
        val file = resultFile(id, attempt)
        return FileProvider.getUriForFile(context, "${context.packageName}.media", file).toString()
    }

    fun photoPreview(uri: Uri, digest: String): ByteArray? {
        if (!matches(uri, digest)) return null
        val source = ImageDecoder.createSource(resolver, uri)
        val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            if (info.mimeType != "image/jpeg") {
                throw MediaProblem("unsupported_media", "Сравнение доступно для JPEG")
            }
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val (width, height) = info.size.let { it.width to it.height }
            val edge = maxOf(width, height)
            if (edge > PHOTO_PREVIEW_EDGE) {
                decoder.setTargetSize(
                    (width.toLong() * PHOTO_PREVIEW_EDGE / edge).toInt().coerceAtLeast(1),
                    (height.toLong() * PHOTO_PREVIEW_EDGE / edge).toInt().coerceAtLeast(1),
                )
            }
        }
        try {
            val bytes = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, bytes)) return null
            return bytes.toByteArray()
        } finally {
            bitmap.recycle()
        }
    }

    fun discard(id: String, attempt: String) {
        requireIdentifier(attempt)
        val dir = folder(id)
        for (extension in listOf("jpg", "mp4")) {
            val output = File(dir, "result-$attempt.$extension")
            if (output.exists() && !output.delete()) {
                throw MediaProblem("cleanup_failed", "Не удалось удалить временную копию")
            }
        }
    }

    fun release(id: String) = synchronized(publicationLock) {
        sources.close(id)
        requireIdentifier(id)
        val dir = File(root, "media/$id")
        if (!dir.exists()) return@synchronized
        val files = dir.listFiles()
            ?: throw MediaProblem("cleanup_failed", "Рабочая папка недоступна")
        for (file in files) {
            if (!file.isFile || !file.delete()) {
                throw MediaProblem("cleanup_failed", "Не удалось очистить рабочую папку")
            }
        }
        if (!dir.delete()) throw MediaProblem("cleanup_failed", "Не удалось удалить рабочую папку")
    }

    fun requestPublicationCancel(id: String, attempt: String) {
        val marker = publicationCancellation(id, attempt)
        synchronized(publicationLock) {
            if (marker.baseFile.parentFile?.isDirectory == true && readMarker(marker) == null) {
                writeMarker(marker, "requested")
            }
        }
    }

    data class TrashConfirmation(val expires: Long?)

    fun recordTrashConfirmation(id: String, operation: String, expires: Long?) {
        writeMarker(trashConfirmation(id, operation), expires?.toString() ?: "trashed")
    }

    fun readTrashConfirmation(id: String, operation: String): TrashConfirmation? {
        val state = readMarker(trashConfirmation(id, operation)) ?: return null
        if (state == "trashed") return TrashConfirmation(null)
        return state.toLongOrNull()?.takeIf { it > 0 }?.let(::TrashConfirmation)
    }

    private fun trashConfirmation(id: String, operation: String): AtomicFile {
        requireIdentifier(id)
        requireIdentifier(operation)
        return AtomicFile(File(root, "media/$id/trash-confirmed-$operation"))
    }

    private fun publicationCancellation(id: String, attempt: String): AtomicFile {
        requireIdentifier(id)
        requireIdentifier(attempt)
        return AtomicFile(File(root, "media/$id/publication-cancel-$attempt"))
    }

    private fun readMarker(marker: AtomicFile): String? = try {
        marker.readFully().toString(Charsets.UTF_8)
    } catch (_: FileNotFoundException) {
        null
    }

    private fun writeMarker(marker: AtomicFile, state: String) {
        val stream = marker.startWrite()
        try {
            stream.write(state.toByteArray(Charsets.UTF_8))
            stream.fd.sync()
            marker.finishWrite(stream)
        } catch (failure: Exception) {
            marker.failWrite(stream)
            throw failure
        }
        if (readMarker(marker) != state) throw IOException("Operation marker was not committed")
    }

    // The caller holds publicationLock and has either found a hidden row or ruled out a prior publication.
    private fun cancelHiddenPublication(marker: AtomicFile, uri: Uri? = null) {
        if (readMarker(marker) == null) return
        writeMarker(marker, "cancelled")
        if (uri != null && resolver.delete(uri, "${MediaStore.MediaColumns.IS_PENDING} = 1", null) != 1) {
            throw MediaProblem("publish_failed", "Не удалось очистить скрытую копию. Повторите сверку.")
        }
        publicationCancelled()
    }

    private fun publicationCancelled(): Nothing =
        throw MediaProblem("publication_cancelled", "Сохранение отменено")

    private fun targetKey(target: PublicationTarget) =
        listOf(target.collection.toString(), target.name, target.relative, target.mime).joinToString("\n")

    private fun reservation(id: String, attempt: String, target: PublicationTarget): JSONObject {
        val journal = PublicationJournal(folder(id))
        val name = "publication-$attempt.json"
        var state = journal.read(name)
        if (state == null || state.optString("phase") == "fresh") {
            state = JSONObject().put("phase", if (state == null) "unknown" else "idle")
                .put("target", targetKey(target))
            journal.write(name, state)
        }
        if (state.optString("target") != targetKey(target) ||
            state.optString("phase") !in setOf("idle", "unknown", "allocating", "reserved")) {
            throw MediaProblem("publication_conflict", "Назначение этой попытки уже изменилось. Выполните сверку задания.")
        }
        return state
    }

    fun reservePublication(
        id: String, attempt: String, displayName: String, mime: String, allowCreate: Boolean,
        destination: Map<*, *>?,
    ): String = synchronized(publicationLock) {
        val target = publicationTarget(id, attempt, displayName, mime, destination, requireAvailable = false)
        val state = reservation(id, attempt, target)
        GalleryDestination.parse(destination, mime).requireAvailable(context)
        findPublication(target)?.let { return@synchronized it.uri.toString() }
        if (!allowCreate) {
            throw MediaProblem("publication_conflict", "Не удалось однозначно найти прежнюю копию. Проверьте файлы и корзину.")
        }
        cancelHiddenPublication(publicationCancellation(id, attempt))
        requireSpace(resultFile(id, attempt).length())
        val journal = PublicationJournal(folder(id))
        journal.write("publication-$attempt.json", state.put("phase", "allocating"))
        val uri = resolver.insert(target.collection, ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, target.name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, target.relative)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }) ?: throw MediaProblem("publish_failed", "Не удалось создать отдельную копию")
        journal.write("publication-$attempt.json", state.put("phase", "reserved").put("uri", uri.toString()))
        uri.toString()
    }

    fun changePublicationDestination(
        id: String, attempt: String, operation: String, displayName: String, mime: String,
        resultDigest: String, oldUri: Uri?, oldDestination: Map<*, *>?, newDestination: Map<*, *>?,
        verifyPrepared: PreparedCheck?,
    ): Map<String, Any?> = synchronized(publicationLock) {
        requireIdentifier(operation)
        require(resultDigest.matches(Regex("[a-f0-9]{64}")))
        val old = publicationTarget(id, attempt, displayName, mime, oldDestination, requireAvailable = false)
        val next = publicationTarget(id, attempt, displayName, mime, newDestination, requireAvailable = false)
        oldUri?.let { requirePublicationUri(old, it) }
        val journal = PublicationJournal(folder(id))
        val markerName = "publication-move-$attempt-$operation.json"
        var marker = journal.read(markerName)
        if (marker != null && (marker.optString("old") != targetKey(old) ||
            marker.optString("next") != targetKey(next) || marker.optString("digest") != resultDigest ||
            marker.optString("requestedUri") != (oldUri?.toString() ?: ""))) {
            throw MediaProblem("publication_conflict", "Параметры смены места не совпали с журналом.")
        }
        if (marker == null || marker.optString("step") == "prepared") {
            val state = reservation(id, attempt, old)
            val row = if (state.optString("phase") == "idle" && oldUri == null) null else {
                if (GalleryDestination.parse(oldDestination, mime).volume !in MediaStore.getExternalVolumeNames(context)) {
                    throw MediaProblem("destination_unavailable", "Прежний накопитель недоступен. Подключите его для сверки: пока неизвестно, успела ли сохраниться копия. Готовый результат удерживается.")
                }
                findPublication(old, marker?.optString("uri")?.takeIf { it.isNotEmpty() }?.let(Uri::parse) ?: oldUri)
            }
            if (row != null && !row.pending) {
                return@synchronized published(row, resultDigest) + mapOf("status" to "published")
            }
            if (row != null && (row.name != old.name || row.relative != old.relative)) {
                throw MediaProblem("publication_conflict", "Прежняя скрытая копия перемещена или переименована. Проверьте файлы.")
            }
            cancelHiddenPublication(publicationCancellation(id, attempt), row?.uri)
            val output = resultFile(id, attempt)
            if (!output.isFile || output.digest() != resultDigest ||
                MediaValidation.inspect(output, decodeSamples = false).mime != mime) {
                throw MediaProblem("output_changed", "Рабочая копия недоступна или изменилась. Отмените сохранение и обработайте исходник заново.")
            }
            if (verifyPrepared != null) validatePreparedCopy(id, attempt, resultDigest, verifyPrepared)
            if (marker == null) {
                marker = JSONObject().put("old", targetKey(old)).put("next", targetKey(next))
                    .put("digest", resultDigest).put("requestedUri", oldUri?.toString() ?: "")
                    .put("uri", row?.uri?.toString() ?: "").put("step", "prepared")
                journal.write(markerName, marker)
            }
            if (row != null) {
                val count = resolver.delete(row.uri,
                    "${MediaStore.MediaColumns.IS_PENDING} = 1 AND ${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} = ? AND ${MediaStore.MediaColumns.OWNER_PACKAGE_NAME} = ? AND ${MediaStore.MediaColumns.MIME_TYPE} = ?",
                    arrayOf(old.name, old.relative, context.packageName, old.mime))
                if (count != 1 && findPublication(old, row.uri) != null) {
                    throw MediaProblem("publication_conflict", "Состояние прежней копии изменилось. Повторите сверку.")
                }
            }
            marker.put("step", "retired")
            journal.write(markerName, marker)
        }
        if (marker.optString("step") !in setOf("retired", "done")) {
            throw MediaProblem("publication_conflict", "Неизвестный этап смены места. Рабочая копия удерживается.")
        }
        if (marker.optString("step") == "retired") {
            val state = journal.read("publication-$attempt.json")
            if (state?.optString("target") !in setOf(targetKey(old), targetKey(next))) {
                throw MediaProblem("publication_conflict", "Назначение этой попытки уже изменилось.")
            }
            if (state?.optString("target") != targetKey(next)) {
                journal.write("publication-$attempt.json", JSONObject().put("phase", "idle").put("target", targetKey(next)))
            }
            journal.write(markerName, marker.put("step", "done"))
        }
        reservation(id, attempt, next)
        mapOf("status" to "changed")
    }

    fun publish(
        id: String,
        attempt: String,
        resultDigest: String,
        displayName: String,
        mime: String,
        uri: Uri,
        verifyPrepared: PreparedCheck?,
        destination: Map<*, *>?,
    ): Map<String, Any?> {
        val target = publicationTarget(id, attempt, displayName, mime, destination)
        requirePublicationUri(target, uri)
        reservation(id, attempt, target)
        val marker = publicationCancellation(id, attempt)
        val row = findPublication(target, uri) ?: run {
            if (synchronized(publicationLock) { readMarker(marker) == "cancelled" }) publicationCancelled()
            throw MediaProblem("publication_conflict", "Прежняя копия недоступна. Проверьте файлы и корзину.")
        }
        if (!row.pending) return published(row, resultDigest)
        if (row.name != target.name || row.relative != target.relative) {
            throw MediaProblem("publication_conflict", "Незавершённая копия была переименована или перемещена.")
        }
        synchronized(publicationLock) { cancelHiddenPublication(marker, uri) }
        if (verifyPrepared != null) validatePreparedCopy(id, attempt, resultDigest, verifyPrepared)
        val verifiedPending = try {
            matches(uri, resultDigest)
        } catch (_: FileNotFoundException) {
            false
        }
        if (!verifiedPending) {
            val output = resultFile(id, attempt)
            if (output.digest() != resultDigest || MediaValidation.inspect(output, decodeSamples = false).mime != mime) {
                throw MediaProblem("output_changed", "Рабочая копия результата изменилась")
            }
            val fd = resolver.openFileDescriptor(uri, "rwt")
                ?: throw MediaProblem("publish_failed", "Не удалось открыть выход для записи")
            android.os.ParcelFileDescriptor.AutoCloseOutputStream(fd).use { sink ->
                requireSpace(output.length())
                output.inputStream().use { it.copyTo(sink) }
                sink.fd.sync()
            }
            if (!matches(uri, resultDigest)) {
                throw MediaProblem("publish_failed", "Байты сохранённой копии не совпали")
            }
        }
        synchronized(publicationLock) {
            val current = findPublication(target, uri)
                ?: throw MediaProblem("publication_conflict", "Сохранённая копия больше недоступна.")
            if (current.pending) {
                cancelHiddenPublication(marker, uri)
                val count = resolver.update(uri, ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                }, null, null)
                if (count != 1) throw MediaProblem("publish_failed", "Не удалось завершить сохранение")
            }
        }
        val finished = findPublication(target, uri)
            ?: throw MediaProblem("publication_conflict", "Сохранённая копия больше недоступна.")
        return published(finished, resultDigest)
    }

    data class PreparedCheck(val sourceDigest: String?, val countFrames: Boolean, val keepPhotoMetadata: Boolean, val keepVideoMetadata: Boolean = false, val conversion: String? = null)

    private fun validatePreparedCopy(id: String, attempt: String, resultDigest: String, check: PreparedCheck) {
        val source = sourceFileIfPresent(id)
        if (check.sourceDigest == null || source == null || !source.isFile || source.digest() != check.sourceDigest) {
            throw MediaProblem("source_changed", "Рабочий исходник недоступен или изменился. Выберите тот же исходник снова; скрытая копия удерживается.")
        }
        val output = resultFile(id, attempt)
        if (output.digest() != resultDigest) {
            throw MediaProblem("output_changed", "Рабочая копия результата изменилась")
        }
        try {
            val original = MediaValidation.inspect(
                source, decodeSamples = false, countFrames = check.countFrames, checkAudioTiming = true,
            )
            val copy = MediaValidation.inspect(output, countFrames = check.countFrames, checkAudioTiming = true)
            val codec = if (check.countFrames && mayUseHevc(original, check.conversion) &&
                copy.videoCodec == MediaFormat.MIMETYPE_VIDEO_HEVC) MediaFormat.MIMETYPE_VIDEO_HEVC
                else MediaFormat.MIMETYPE_VIDEO_AVC
            MediaValidation.compare(original, copy, check.keepPhotoMetadata, check.conversion, codec)
            if (check.conversion == "full-to-limited") VideoLuma.verifyRangeConversion(source, output, original, copy) { false }
            if (original.mime == "video/mp4") {
                val wanted = if (check.keepVideoMetadata) MediaValidation.capture(source, original)
                    else Mp4CaptureMetadata.Capture(0, 0, emptyList())
                if (!wanted.same(Mp4CaptureMetadata.read(output))) throw MediaProblem("metadata_changed", "Дата или GPS подготовленной копии не прошли проверку")
            }
        } catch (failure: MediaProblem) {
            throw MediaProblem("publication_invalid", "${failure.message}. Повторите обработку файла.")
        }
    }

    fun discardInvalidPublication(
        id: String, attempt: String, displayName: String, mime: String, uri: Uri?,
        destination: Map<*, *>?,
    ) = synchronized(publicationLock) {
        val target = publicationTarget(id, attempt, displayName, mime, destination)
        uri?.let { requirePublicationUri(target, it) }
        findPublication(target, uri)?.let { row ->
            if (!row.pending || row.name != target.name || row.relative != target.relative) {
                throw MediaProblem("publication_conflict", "Состояние прежней копии изменилось. Проверьте файлы.")
            }
            if (resolver.delete(row.uri, "${MediaStore.MediaColumns.IS_PENDING} = 1", null) != 1) {
                throw MediaProblem("publish_failed", "Не удалось очистить скрытую копию. Повторите сверку.")
            }
        }
        discard(id, attempt)
    }

    private fun requirePublicationUri(target: PublicationTarget, uri: Uri) {
        val rowId = uri.lastPathSegment?.toLongOrNull()
        require(rowId != null && rowId > 0 && uri == ContentUris.withAppendedId(target.collection, rowId))
    }

    private data class PublicationTarget(val collection: Uri, val name: String, val relative: String, val mime: String)

    fun checkDestination(mime: String, destination: Map<*, *>?) {
        GalleryDestination.parse(destination, mime).requireAvailable(context)
    }

    private fun publicationTarget(id: String, attempt: String, displayName: String, mime: String,
        destination: Map<*, *>?, requireAvailable: Boolean = true): PublicationTarget {
        requireIdentifier(id)
        requireIdentifier(attempt)
        require(mime == "image/jpeg" || mime == "video/mp4")
        val photo = mime == "image/jpeg"
        val selected = GalleryDestination.parse(destination, mime)
        if (requireAvailable) selected.requireAvailable(context)
        val collection = if (photo) {
            MediaStore.Images.Media.getContentUri(selected.volume)
        } else {
            MediaStore.Video.Media.getContentUri(selected.volume)
        }
        val stem = displayName.substringBeforeLast('.').replace(Regex("[^\\p{L}\\p{N} _-]"), "_")
            .trim().take(40).ifEmpty { "SmartCompressor" }
        val extension = if (photo) "jpg" else "mp4"
        return PublicationTarget(collection, "$stem-$id-$attempt.$extension", selected.relative, mime)
    }

    private data class PublicationRow(val uri: Uri, val pending: Boolean, val name: String, val relative: String)

    private fun published(row: PublicationRow, digest: String): Map<String, Any?> {
        if (row.pending || !matches(row.uri, digest)) {
            throw MediaProblem("publication_conflict", "Сохранённая копия изменилась или не читается.")
        }
        return mapOf("uri" to row.uri.toString(), "sha256" to digest, "name" to row.name, "location" to row.relative)
    }

    @Suppress("DEPRECATION")
    private fun findPublication(target: PublicationTarget, uri: Uri? = null): PublicationRow? {
        val columns = arrayOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.IS_PENDING,
            MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.RELATIVE_PATH,
            MediaStore.MediaColumns.OWNER_PACKAGE_NAME, MediaStore.MediaColumns.MIME_TYPE,
        )
        val source = uri ?: target.collection
        val selection = if (uri == null) {
            "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.OWNER_PACKAGE_NAME} = ?"
        } else null
        val args = if (uri == null) arrayOf(target.name, context.packageName) else null
        val includesTrash = Build.VERSION.SDK_INT >= 30
        val rows = if (includesTrash) {
            resolver.query(source, columns + MediaStore.MediaColumns.IS_TRASHED, Bundle().apply {
                if (selection != null) {
                    putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
                    putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
                }
                putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
                putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
            }, null)
        } else {
            resolver.query(MediaStore.setIncludePending(source), columns, selection, args, null)
        } ?: throw MediaProblem("publish_failed", "Не удалось проверить существующую копию")
        return rows.use { cursor ->
            if (!cursor.moveToFirst()) return@use null
            if (cursor.getString(4) != context.packageName || cursor.getString(5) != target.mime) {
                throw MediaProblem("publication_conflict", "Запись копии больше не соответствует заданию.")
            }
            if (includesTrash && cursor.getInt(6) != 0) {
                throw MediaProblem("publication_conflict", "Копия в корзине. Восстановите её и повторите сохранение.")
            }
            val row = PublicationRow(
                ContentUris.withAppendedId(target.collection, cursor.getLong(0)),
                cursor.getInt(1) == 1,
                cursor.getString(2),
                cursor.getString(3),
            )
            if (cursor.moveToNext()) throw MediaProblem("publication_conflict", "Найдены несколько копий.")
            row
        }
    }

    fun matches(uri: Uri, expectedDigest: String): Boolean {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        val view = if (Build.VERSION.SDK_INT >= 29 && uri.authority == MediaStore.AUTHORITY &&
            context.checkSelfPermission(android.Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED
        ) MediaStore.setRequireOriginal(uri) else uri
        return resolver.openInputStream(view)?.use { stream ->
            val digest = MessageDigest.getInstance("SHA-256")
            transfer(stream, null, digest) { false }
            digest.hex() == expectedDigest
        } ?: false
    }

    private fun folder(id: String): File {
        requireIdentifier(id)
        val directory = File(root, "media/$id")
        if (!directory.isDirectory && !directory.mkdirs()) {
            throw MediaProblem("storage_unavailable", "Не удалось открыть рабочее хранилище")
        }
        return directory
    }

    private fun resultFile(id: String, attempt: String): File {
        requireIdentifier(attempt)
        val dir = folder(id)
        return listOf("jpg", "mp4").map { File(dir, "result-$attempt.$it") }.singleOrNull { it.isFile }
            ?: throw MediaProblem("output_missing", "Рабочая копия результата недоступна")
    }

    private fun availableWorkspaceBytes() = StatFs(context.filesDir.path).availableBytes

    private fun requireSpace(required: Long) {
        val available = availableWorkspaceBytes()
        if (required < 0 || required > available || WORKSPACE_RESERVE_BYTES > available - required) {
            throw MediaProblem("no_space", "Недостаточно свободного места для рабочей копии")
        }
    }

    private fun requireIdentifier(id: String) {
        require(id.matches(Regex("[a-f0-9]{32}"))) { "Недопустимый идентификатор задания" }
    }

    private fun File.digest(cancelled: () -> Boolean = { false }): String {
        val digest = MessageDigest.getInstance("SHA-256")
        inputStream().use { transfer(it, null, digest, cancelled = cancelled) }
        return digest.hex()
    }

    private fun MessageDigest.hex() = digest().joinToString("") { "%02x".format(it) }

    private inline fun <T> readSource(action: () -> T): T = try {
        action()
    } catch (_: IOException) {
        throw unavailableSource()
    }

    private fun unavailableSource() = MediaProblem(
        "source_missing", "Исходник недоступен. Для облачного файла проверьте сеть или скачайте его на телефон.",
    )

    private fun transfer(
        source: InputStream, sink: OutputStream?, digest: MessageDigest,
        document: Boolean = false, cancelled: () -> Boolean,
    ) {
        val buffer = ByteArray(128 * 1024)
        var total = 0L
        while (true) {
            if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
            val size = if (document) readSource { source.read(buffer) } else source.read(buffer)
            if (size == -1) break
            total += size
            if (sink != null && total % (8L * 1024 * 1024) < size) requireSpace(0)
            sink?.write(buffer, 0, size)
            digest.update(buffer, 0, size)
        }
    }
}

private object FileSync {
    fun sync(file: File) = java.io.RandomAccessFile(file, "rw").use { it.fd.sync() }
}
