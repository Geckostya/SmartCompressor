package com.example.smart_compressor.media

import android.graphics.BitmapFactory
import androidx.exifinterface.media.ExifInterface
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.container.NalUnitUtil
import java.io.EOFException
import java.io.File
import kotlin.math.abs

internal class MediaProblem(
    val code: String, message: String, val details: Map<String, Any?>? = null,
) : Exception(message)

internal data class VideoColor(val standard: Int, val space: Int, val range: Int, val transfer: Int) {
    val isHdr get() = transfer == C.COLOR_TRANSFER_ST2084 || transfer == C.COLOR_TRANSFER_HLG || space == C.COLOR_SPACE_BT2020

    // Unspecified fields are not a contradiction; known tags must agree.
    fun agreesWith(other: VideoColor): Boolean =
        (standard <= 0 || other.standard <= 0 || standard == other.standard) &&
            (space <= 0 || other.space <= 0 || space == other.space) &&
            (range <= 0 || other.range <= 0 || range == other.range) &&
            (transfer <= 0 || other.transfer <= 0 || transfer == other.transfer)

    fun preservedBy(copy: VideoColor): Boolean =
        (standard == 0 || copy.standard == 0 || standard == copy.standard) &&
            (space == Format.NO_VALUE || space == copy.space) &&
            (range == Format.NO_VALUE || range == copy.range) &&
            (transfer == Format.NO_VALUE || transfer == copy.transfer)
}

// AOSP ColorUtils: extended start (64) + BT.709 matrix (1) * seven
// defined primaries + unspecified primaries (0). This is a matrix,
// not a declaration of BT.709 primaries.
private const val BT709_MATRIX_WITHOUT_PRIMARIES = 71
private const val AUDIO_TIMING_TOLERANCE_US = 150_000L

internal data class AudioTiming(val span: LongRange, val gaps: List<LongRange>) {
    fun preservedBy(copy: AudioTiming): Boolean =
        span.matches(copy.span) &&
            gaps.size == copy.gaps.size &&
            gaps.indices.all { gaps[it].matches(copy.gaps[it]) }

    private fun LongRange.matches(other: LongRange): Boolean =
        abs(first - other.first) <= AUDIO_TIMING_TOLERANCE_US &&
            abs(last - other.last) <= AUDIO_TIMING_TOLERANCE_US
}

internal data class AudioDetails(val channels: Int, val sampleRate: Int, val timing: AudioTiming? = null, val bitrateBps: Int? = null) {
    fun preservedBy(copy: AudioDetails?): Boolean {
        if (copy == null || channels != copy.channels || sampleRate != copy.sampleRate) return false
        val source = timing ?: return true
        return copy.timing?.let(source::preservedBy) == true
    }
}

internal data class MediaDetails(
    val mime: String,
    val width: Int,
    val height: Int,
    val rotation: Int = 0,
    val durationMs: Long = 0,
    val audio: AudioDetails? = null,
    val jpegMetadata: JpegMetadata? = null,
    val exifOrientation: Int = 1,
    val frameCount: Int? = null,
    val pixelAspect: Float = 1f,
    val mp4PixelAspect: Mp4CaptureMetadata.PixelAspect? = null,
    val videoColor: VideoColor? = null,
    val reportedFrameCount: Int? = frameCount,
    val nominalFrameRate: Double? = null,
    val videoBitrateBps: Int? = null,
    val overallBitrateBps: Int? = null,
    val colorSpace: String? = null,
    val videoHasDate: Boolean = false,
    val videoHasLocation: Boolean = false,
    val videoDataBitrateBps: Int? = null,
    val audioDataBitrateBps: Int? = null,
    val videoBitstreamColor: VideoColor? = null,
    val avcColorInfo: AvcColorInfo? = null,
    val videoCodec: String? = null,
    val audioCodec: String? = null,
    val bitDepth: Int? = null,
    val container: VideoContainer? = null,
) {
    val colorConversion: String? get() = when {
        videoColor?.isHdr == true || videoBitstreamColor?.isHdr == true -> "hdr-to-sdr"
        videoColor?.range == C.COLOR_RANGE_FULL -> "full-to-limited"
        videoColor?.standard == BT709_MATRIX_WITHOUT_PRIMARIES &&
            videoColor.range in setOf(C.COLOR_RANGE_LIMITED, Format.NO_VALUE) &&
            videoColor.transfer in setOf(C.COLOR_TRANSFER_SDR, Format.NO_VALUE) &&
            hasConsistentVideoColor &&
            videoCodec in setOf(MediaFormat.MIMETYPE_VIDEO_AVC, MediaFormat.MIMETYPE_VIDEO_VP8, MediaFormat.MIMETYPE_VIDEO_VP9) &&
            (avcColorInfo == null || avcColorInfo.primaries in setOf(1, 2) && avcColorInfo.matrix in setOf(1, 2)) -> "bt709-defaults"
        else -> null
    }

    val hasConsistentVideoColor: Boolean
        get() = videoColor?.let { declared ->
            videoBitstreamColor?.let(declared::agreesWith)
        } ?: true

    val hasAudio: Boolean get() = audio != null
    val displayWidth: Int get() = if (rotation % 180 == 0) width else height
    val displayHeight: Int get() = if (rotation % 180 == 0) height else width
    val displayPixelAspect: Float get() = if (rotation % 180 == 0) pixelAspect else 1f / pixelAspect
    val extension: String get() = if (mime == "image/jpeg") "jpg" else "mp4"

    fun report(): Map<String, Any?> = mapOf(
        "schema" to 1, "mime" to mime,
        "container" to container?.label, "colorConversion" to colorConversion,
        "videoCodec" to videoCodec, "audioCodec" to audioCodec, "bitDepth" to bitDepth,
        "width" to displayWidth, "height" to displayHeight,
        "encodedWidth" to width, "encodedHeight" to height,
        "rotation" to rotation.takeIf { mime == "video/mp4" },
        "exifOrientation" to exifOrientation.takeIf { mime == "image/jpeg" },
        "durationMs" to durationMs.takeIf { mime == "video/mp4" },
        "frameCount" to reportedFrameCount,
        "nominalFrameRate" to nominalFrameRate,
        "videoBitrateBps" to videoBitrateBps,
        "overallBitrateBps" to overallBitrateBps,
        "videoDataBitrateBps" to videoDataBitrateBps,
        "audioDataBitrateBps" to audioDataBitrateBps,
        "pixelAspectRatio" to displayPixelAspect.toDouble().takeIf { mime == "video/mp4" },
        "hasAudio" to hasAudio, "audioChannels" to audio?.channels,
        "audioSampleRate" to audio?.sampleRate, "audioBitrateBps" to audio?.bitrateBps,
        "hasDate" to (jpegMetadata?.hasDate ?: videoHasDate),
        "hasLocation" to (jpegMetadata?.hasLocation ?: videoHasLocation),
        "hasExtraExif" to jpegMetadata?.hasExtraTags,
        "colorTagsConflict" to !hasConsistentVideoColor,
        "colorSpace" to (colorSpace ?: when (videoColor?.standard) {
            MediaFormat.COLOR_STANDARD_BT601_PAL -> "bt601-pal"
            MediaFormat.COLOR_STANDARD_BT601_NTSC -> "bt601-ntsc"
            else -> when (videoColor?.space) {
                C.COLOR_SPACE_BT601 -> "bt601"
                C.COLOR_SPACE_BT709 -> "bt709"
                C.COLOR_SPACE_BT2020 -> "bt2020"
                else -> null
            }
        }),
        "colorRange" to when (videoColor?.range) {
            C.COLOR_RANGE_FULL -> "full"
            C.COLOR_RANGE_LIMITED -> "limited"
            else -> null
        },
        "colorTransfer" to when (videoColor?.transfer) {
            C.COLOR_TRANSFER_LINEAR -> "linear"
            C.COLOR_TRANSFER_SDR -> "sdr"
            C.COLOR_TRANSFER_ST2084 -> "pq"
            C.COLOR_TRANSFER_HLG -> "hlg"
            else -> null
        },
    )

    fun describe() = mapOf(
        "mime" to mime, "width" to displayWidth, "height" to displayHeight,
        "durationMs" to durationMs, "hasAudio" to hasAudio,
        "hasDate" to (jpegMetadata?.hasDate ?: videoHasDate), "hasLocation" to (jpegMetadata?.hasLocation ?: videoHasLocation),
        "media" to report(),
    )
}

internal object MediaValidation {
    // File/URI APIs represent lengths with a signed 64-bit value.
    const val MAX_BYTES = Long.MAX_VALUE

    fun inspect(
        file: File,
        decodeSamples: Boolean = true,
        countFrames: Boolean = false,
        checkAudioTiming: Boolean = false,
        report: Boolean = false,
        metadataOnly: Boolean = false,
        timings: MediaTimings? = null,
    ): MediaDetails {
        if (!file.isFile || file.length() < 12) bad("Файл пуст или повреждён")
        val header = ByteArray(12)
        file.inputStream().use { stream ->
            if (stream.read(header) != header.size) bad("Не удалось прочитать заголовок")
        }
        if (header[0] == 0xff.toByte() && header[1] == 0xd8.toByte()) {
            return photo(file, metadataOnly, timings)
        }
        val inventory = VideoContainer.detect(header, file)
            ?: unsupported("Не распознан контейнер видео или JPEG")
        return video(file, inventory, decodeSamples, countFrames, checkAudioTiming, report, timings)
    }

    fun compare(
        source: MediaDetails, result: MediaDetails, keepPhotoMetadata: Boolean, conversion: String? = null,
        outputCodec: String = MediaFormat.MIMETYPE_VIDEO_AVC,
    ) {
        if (result.mime == "video/mp4" &&
            (result.container != VideoContainer.MP4 || result.videoCodec != outputCodec ||
                (result.hasAudio && result.audioCodec != MediaFormat.MIMETYPE_AUDIO_AAC))
        ) unsupported("Видео или звук в готовой копии не соответствуют параметрам кодирования")
        if (source.mime != result.mime ||
            source.displayWidth != result.displayWidth ||
            source.displayHeight != result.displayHeight ||
            abs(source.durationMs - result.durationMs) > 150
        ) {
            Log.w("SmartCompressor", "Video geometry/timing validation: source=${source.displayWidth}x${source.displayHeight}/${source.rotation}/${source.durationMs}ms output=${result.displayWidth}x${result.displayHeight}/${result.rotation}/${result.durationMs}ms")
            throw MediaProblem("invalid_media", "Основные характеристики копии отличаются от исходника")
        }
        if (source.frameCount != null && result.frameCount != source.frameCount) {
            Log.w("SmartCompressor", "Video frame count changed: source=${source.frameCount} result=${result.frameCount}")
            throw MediaProblem(
                "video_frame_loss",
                "Не удалось сохранить исходное число кадров. Можно попробовать сжатие на ПК.",
            )
        }
        val audio = source.audio
        if (audio?.preservedBy(result.audio) == false || (audio == null && result.audio != null)) {
            throw MediaProblem("video_audio_changed", "Копия изменила параметры или временную структуру звука")
        }
        val sourceAspect = source.displayPixelAspect
        val resultAspect = result.displayPixelAspect
        if (abs(sourceAspect - resultAspect) > maxOf(sourceAspect, resultAspect) * 1e-6f) {
            throw MediaProblem("video_aspect_changed", "Копия изменила пропорции видео")
        }
        if (!result.hasConsistentVideoColor) {
            Log.w("SmartCompressor", "Inconsistent output color: format="+result.videoColor+" avc="+result.videoBitstreamColor)
            throw MediaProblem(
                "video_color_changed",
                "Цветовые теги MP4 и H.264 готовой копии различаются. Копия не сохранена.",
            )
        }
        val fullToLimited = conversion == "full-to-limited" && source.colorConversion == conversion
        val hdrToSdr = conversion == "hdr-to-sdr" && source.colorConversion == conversion
        val requestedColor = when {
            hdrToSdr || conversion == "bt709-defaults" && source.colorConversion == conversion -> VideoColor(MediaFormat.COLOR_STANDARD_BT709, C.COLOR_SPACE_BT709, C.COLOR_RANGE_LIMITED, C.COLOR_TRANSFER_SDR)
            fullToLimited -> source.videoColor?.copy(range = C.COLOR_RANGE_LIMITED)
            else -> source.videoColor
        }
        if (requestedColor != null &&
            (result.videoColor == null || !requestedColor.preservedBy(result.videoColor))
        ) {
            Log.w("SmartCompressor", "Color validation: source="+source.videoColor+" output="+result.videoColor+" bitstream="+result.videoBitstreamColor)
            throw MediaProblem("video_color_changed", "Копия изменила цветовые параметры видео")
        }
        // Where platform and VUI agree, retain exact primaries and matrix, not
        // just Media3's merged BT.601. Contradictory input follows the existing
        // explicit platform-color processing path and its separate validation.
        val exact = source.avcColorInfo?.let { if (fullToLimited) it.copy(fullRange = false) else it }
        if (!hdrToSdr && exact != null && exact.androidStandard != 0 && source.hasConsistentVideoColor &&
            (result.avcColorInfo?.let(exact::preservedBy) ?: (
                // An unspecified output VUI is legal when the MP4 explicitly
                // retains the standard/range/transfer. With no VUI description,
                // this standard comes from Android's container interpretation.
                result.videoColor?.standard == exact.androidStandard &&
                    result.videoColor.range == (if (exact.fullRange) C.COLOR_RANGE_FULL else C.COLOR_RANGE_LIMITED) &&
                    result.videoColor.transfer == C.COLOR_TRANSFER_SDR
            )) != true
        ) {
            Log.w("SmartCompressor", "Exact AVC color validation: source=$exact output=${result.avcColorInfo} container=${result.videoColor}")
            throw MediaProblem("video_color_changed", "Копия изменила цветовые параметры H.264")
        }
        if (source.mime == "image/jpeg") {
            val original = source.jpegMetadata!!
            val copy = result.jpegMetadata!!
            if (result.exifOrientation != ExifInterface.ORIENTATION_NORMAL) {
                bad("Не удалось нормализовать ориентацию JPEG")
            }
            if (copy.capture != original.capture.takeIf { keepPhotoMetadata && original.hasDate }.orEmpty()) {
                bad("Не удалось подтвердить дату JPEG")
            }
            if (copy.position != original.position.takeIf { keepPhotoMetadata && original.hasLocation }.orEmpty()) {
                bad("Не удалось подтвердить политику геометки JPEG")
            }
            if (copy.hasExtraTags) bad("Копия содержит непредусмотренные метаданные JPEG")
        }
    }

    /** Bulk entropy scan: BufferedInputStream.read() otherwise takes a monitor
     * for every encoded byte, which dominates validation of large JPEGs. */
    private class JpegInput(file: File) : java.io.Closeable {
        private val stream = file.inputStream()
        private val buffer = ByteArray(64 * 1024)
        private var position = 0
        private var count = 0

        private fun refill() {
            if (position < count) return
            count = stream.read(buffer)
            position = 0
            if (count < 0) throw EOFException()
        }

        fun readUnsignedByte(): Int {
            refill()
            return buffer[position++].toInt() and 0xff
        }

        fun readUnsignedShort() = (readUnsignedByte() shl 8) or readUnsignedByte()

        fun skipBytes(bytes: Int): Int {
            var remaining = bytes
            while (remaining > 0) {
                refill()
                val step = minOf(remaining, count - position)
                position += step
                remaining -= step
            }
            return bytes
        }

        fun marker(inScan: Boolean): Int {
            if (inScan) {
                do {
                    refill()
                    while (position < count && buffer[position] != 0xff.toByte()) position++
                } while (position == count)
            }
            if (readUnsignedByte() != 0xff) bad("JPEG не читается")
            var marker: Int
            do { marker = readUnsignedByte() } while (marker == 0xff)
            return marker
        }

        fun atEnd(): Boolean = try {
            readUnsignedByte()
            false
        } catch (_: EOFException) { true }

        override fun close() = stream.close()
    }

    private fun requireSingleJpeg(file: File) {
        try {
            JpegInput(file).use { input ->
                if (input.readUnsignedShort() != 0xffd8) bad("JPEG не читается")
                var inScan = false
                while (true) {
                    val marker = input.marker(inScan)
                    if (inScan && (marker == 0x00 || marker in 0xd0..0xd7)) continue
                    when (marker) {
                        0xd9 -> {
                            if (!input.atEnd()) {
                                unsupported("JPEG содержит дополнительные данные после основного изображения")
                            }
                            return
                        }
                        0x01 -> continue // TEM is a standalone marker.
                        0x00, in 0xd0..0xd8 -> bad("JPEG не читается")
                    }
                    val length = input.readUnsignedShort()
                    if (length < 2 || input.skipBytes(length - 2) != length - 2) {
                        bad("JPEG не читается")
                    }
                    inScan = marker == 0xda
                }
            }
        } catch (_: EOFException) {
            unsupported("JPEG не завершён")
        }
    }

    private fun photo(file: File, metadataOnly: Boolean, timings: MediaTimings?): MediaDetails {
        if (!metadataOnly) {
            if (timings == null) requireSingleJpeg(file)
            else timings.measure("sampleWalks") { requireSingleJpeg(file) }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val width = bounds.outWidth
        val height = bounds.outHeight
        if (width <= 0 || height <= 0) bad("JPEG не читается")
        if (bounds.outColorSpace?.isSrgb == false) unsupported("Поддерживается JPEG в sRGB")
        var sample = 1
        while (maxOf(width, height) / sample > 512 && sample <= Int.MAX_VALUE / 2) sample *= 2
        val bitmap = if (metadataOnly) null else BitmapFactory.decodeFile(
            file.path, BitmapFactory.Options().apply { inSampleSize = sample },
        ) ?: if (metadataOnly) null else bad("Не удалось декодировать JPEG")
        try {
            if (Build.VERSION.SDK_INT >= 34 && bitmap?.hasGainmap() == true) {
                unsupported("Фото Ultra HDR пока не поддерживается")
            }
        } finally {
            bitmap?.recycle()
        }
        val exif = ExifInterface(file.path)
        val rawOrientation = exif.getAttributeInt(
            ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_UNDEFINED,
        )
        val orientation = if (rawOrientation == ExifInterface.ORIENTATION_UNDEFINED) {
            ExifInterface.ORIENTATION_NORMAL
        } else {
            rawOrientation
        }
        if (orientation !in 1..8) unsupported("Нестандартная EXIF-ориентация JPEG")
        return MediaDetails(
            "image/jpeg", width, height,
            rotation = if (orientation in 5..8) 90 else 0,
            jpegMetadata = JpegMetadata.read(exif),
            exifOrientation = orientation,
            colorSpace = "srgb".takeIf { bounds.outColorSpace?.isSrgb == true },
        )
    }

    private fun video(
        file: File, inventory: VideoContainer.Inventory, decodeSamples: Boolean, countFrames: Boolean, checkAudioTiming: Boolean, report: Boolean,
        timings: MediaTimings?,
    ): MediaDetails {
        val extractor = MediaExtractor()
        val retriever = MediaMetadataRetriever()
        try {
            val container = inventory.container
            val containerTracks = inventory.trackCount
            try { extractor.setDataSource(file.path) }
            catch (_: java.io.IOException) { unsupported("Android не смог прочитать контейнер ${container.label}") }
            var video: MediaFormat? = null
            var videoIndex = -1
            var audio: AudioDetails? = null
            var audioIndex = -1
            var audioCodec: String? = null
            val tracks = (0 until minOf(extractor.trackCount, 16)).map { index ->
                val track = extractor.getTrackFormat(index)
                mapOf(
                    "index" to index, "mime" to track.getString(MediaFormat.KEY_MIME),
                    "width" to track.number(MediaFormat.KEY_WIDTH).takeIf { it > 0 },
                    "height" to track.number(MediaFormat.KEY_HEIGHT).takeIf { it > 0 },
                    "channels" to track.number(MediaFormat.KEY_CHANNEL_COUNT).takeIf { it > 0 },
                    "sampleRate" to track.number(MediaFormat.KEY_SAMPLE_RATE).takeIf { it > 0 },
                )
            }
            var videoDiagnostics: Map<String, Any?> = emptyMap()
            val trackSummary = tracks.joinToString("; ") { track ->
                val label = when (val mime = track["mime"]) {
                    MediaFormat.MIMETYPE_VIDEO_AVC -> "H.264"
                    MediaFormat.MIMETYPE_VIDEO_HEVC -> "HEVC/H.265"
                    MediaFormat.MIMETYPE_AUDIO_AAC -> "AAC"
                    MediaFormat.MIMETYPE_AUDIO_MPEG -> "MP3"
                    else -> mime ?: "кодек неизвестен"
                }
                "${(track["index"] as Int) + 1}: $label"
            }
            fun rejectTrack(reason: String): Nothing = throw MediaProblem(
                "unsupported_media", "$reason\nДорожки Android: $trackSummary",
                mapOf("trackCount" to containerTracks, "extractorTrackCount" to extractor.trackCount, "tracks" to tracks) + videoDiagnostics,
            )
            if (containerTracks != extractor.trackCount || containerTracks > 2) rejectTrack(
                "В ${container.label} $containerTracks дорожек, Android распознал ${extractor.trackCount}. Эта версия сохраняет одно видео и один звук; субтитры и дополнительные дорожки не удаляются молча.",
            )
            repeat(extractor.trackCount) { index ->
                val track = extractor.getTrackFormat(index)
                val trackMime = track.getString(MediaFormat.KEY_MIME)
                when (trackMime) {
                    MediaFormat.MIMETYPE_VIDEO_AVC, MediaFormat.MIMETYPE_VIDEO_HEVC,
                    MediaFormat.MIMETYPE_VIDEO_VP8, MediaFormat.MIMETYPE_VIDEO_VP9 -> {
                        if (video != null) rejectTrack("В MP4 несколько видеодорожек. Эта версия не умеет сохранить их все.")
                        video = track
                        videoIndex = index
                    }
                    MediaFormat.MIMETYPE_AUDIO_AAC, MediaFormat.MIMETYPE_AUDIO_MPEG,
                    MediaFormat.MIMETYPE_AUDIO_OPUS, MediaFormat.MIMETYPE_AUDIO_VORBIS, MediaFormat.MIMETYPE_AUDIO_RAW -> {
                        val channels = track.number(MediaFormat.KEY_CHANNEL_COUNT)
                        val sampleRate = track.number(MediaFormat.KEY_SAMPLE_RATE)
                        if (audio != null || channels !in 1..2 || sampleRate <= 0) {
                            rejectTrack("Звук $trackMime: каналов $channels, частота $sampleRate Гц. Поддерживается одна дорожка, моно или стерео; звук не отключается и не сводится молча.")
                        }
                        audio = AudioDetails(channels, sampleRate, bitrateBps = track.number(MediaFormat.KEY_BIT_RATE).takeIf { it > 0 })
                        audioIndex = index
                        audioCodec = trackMime
                    }
                    else -> rejectTrack("Дорожка ${index + 1}: ${trackMime ?: "кодек не определён"}. Она пока не поддерживается и не будет удалена из копии молча.")
                }
            }
            val format = video ?: bad("В ${container.label} отсутствует поддерживаемая видеодорожка")
            val videoCodec = format.getString(MediaFormat.KEY_MIME)!!
            val sps = if (videoCodec == MediaFormat.MIMETYPE_VIDEO_AVC) format.avcSps() else null
            val hevc = if (videoCodec == MediaFormat.MIMETYPE_VIDEO_HEVC) format.hevcSps() else null
            val avcColor = format.getByteBuffer("csd-0")?.duplicate()?.takeIf { sps != null }?.let { buffer ->
                AvcColorInfo.read(ByteArray(buffer.remaining()).also { buffer.get(it) })
            }
            val bitstreamColor = sps?.let { VideoColor(avcColor?.androidStandard ?: 0, it.colorSpace, it.colorRange, it.colorTransfer) }
                ?: hevc?.let { VideoColor(0, it.colorSpace, it.colorRange, it.colorTransfer) }
            val bitDepth = (sps?.bitDepthLumaMinus8 ?: hevc?.bitDepthLumaMinus8)?.plus(8) ?: when (videoCodec) {
                MediaFormat.MIMETYPE_VIDEO_VP8 -> 8
                MediaFormat.MIMETYPE_VIDEO_VP9 -> if (vp9Profile(extractor, videoIndex) == 0) 8 else
                    rejectTrack("Доступен VP9 Profile 0 (8 бит, 4:2:0). Для этого профиля преобразование пока недоступно.")
                else -> null
            }
            val color = format.videoColor(bitstreamColor, videoCodec == MediaFormat.MIMETYPE_VIDEO_HEVC)
            val rawStandard = format.number(MediaFormat.KEY_COLOR_STANDARD)
            videoDiagnostics = mapOf(
                "videoCodec" to videoCodec, "bitDepth" to bitDepth,
                "platformColorStandard" to rawStandard,
                "platformColorTransfer" to format.number(MediaFormat.KEY_COLOR_TRANSFER),
                "bitstreamColorSpace" to bitstreamColor?.space,
                "bitstreamColorTransfer" to bitstreamColor?.transfer,
            )
            val hdr = color.isHdr || bitstreamColor?.isHdr == true
            if (hdr && (hevc == null || bitstreamColor == null ||
                    bitstreamColor.transfer !in setOf(C.COLOR_TRANSFER_ST2084, C.COLOR_TRANSFER_HLG) ||
                    !color.agreesWith(bitstreamColor))) {
                rejectTrack("Параметры HDR не подтверждены. Преобразование требует HEVC с согласованными параметрами PQ или HLG.")
            }
            if (!hdr && bitDepth != null && bitDepth != 8) rejectTrack(
                "Видео $bitDepth-битное. Копия H.264 здесь 8-битная; снижение глубины цвета требует отдельного выбора и пока не выполняется.",
            )
            if (videoCodec == MediaFormat.MIMETYPE_VIDEO_HEVC && rawStandard !in setOf(0, MediaFormat.COLOR_STANDARD_BT709, MediaFormat.COLOR_STANDARD_BT601_PAL,
                    MediaFormat.COLOR_STANDARD_BT601_NTSC, MediaFormat.COLOR_STANDARD_BT2020)) {
                rejectTrack("Android сообщил неизвестный цветовой стандарт ($rawStandard). Цвет не подтверждён; подмена другим стандартом не выполняется.")
            }
            if (hevc != null && (hevc.chromaFormatIdc != 1 || hevc.bitDepthChromaMinus8 !in (if (hdr) 0..2 else 0..0))) {
                rejectTrack("Профиль HEVC имеет неподдерживаемый цветовой формат. Эта версия принимает SDR 8-бит 4:2:0 и не меняет его молча.")
            }
            if (!hdr && hevc != null && (bitstreamColor == null || bitstreamColor.space !in setOf(C.COLOR_SPACE_BT709, C.COLOR_SPACE_BT601) ||
                    bitstreamColor.transfer != C.COLOR_TRANSFER_SDR ||
                    bitstreamColor.range !in setOf(C.COLOR_RANGE_FULL, C.COLOR_RANGE_LIMITED))) {
                rejectTrack("В HEVC не подтверждены параметры SDR-цвета. Неизвестный или широкий цветовой профиль не заменяется на BT.709 молча.")
            }
            val mp4PixelAspect = try { if (container.iso) Mp4CaptureMetadata.readPixelAspect(file) else null }
                catch (_: Exception) { unsupported("Не удалось безопасно прочитать пропорции пикселей MP4") }
            val width = format.number(MediaFormat.KEY_WIDTH)
            val height = format.number(MediaFormat.KEY_HEIGHT)
            Log.d("SmartCompressor", "Inspected geometry platform=${width}x${height} AVC=${sps?.width}x${sps?.height} HEVC=${hevc?.width}x${hevc?.height}")
            if (width <= 0 || height <= 0) bad("Не удалось определить размеры видео")
            retriever.setDataSource(file.path)
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: bad("Не удалось определить длительность видео")
            if (duration < 1) unsupported("Не удалось определить положительную длительность видео")
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            if (rotation !in listOf(0, 90, 180, 270)) unsupported("Нестандартный поворот видео")
            // Thumbnail decoding uses a different path from HDR tone mapping
            // and can fail before a compatible Transformer has been tried.
            // The SDR result still must pass the decode probe below.
            if (decodeSamples && !hdr) {
                for (position in listOf(0L, duration / 2, duration * 9 / 10).distinct()) {
                    val frame = retriever.getScaledFrameAtTime(
                        position * 1000, MediaMetadataRetriever.OPTION_CLOSEST, 128, 128,
                    ) ?: rejectTrack("Android не смог декодировать контрольный кадр $videoCodec. Копия не создана.")
                    frame.recycle()
                }
            }
            fun <T> walk(action: () -> T): T = timings?.measure("sampleWalks", action) ?: action()
            val checkedAudio = if (checkAudioTiming) {
                audio?.copy(timing = walk { audioTiming(extractor, audioIndex) })
            } else audio
            val frames = if (countFrames) walk { countVideoSamples(extractor, videoIndex) }
            else if (report) {
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)
                    ?.toIntOrNull()?.takeIf { it > 0 }
                    ?: walk { countVideoSamples(extractor, videoIndex) }
            } else null
            val measure = countFrames || report
            fun trackDuration(index: Int): Long = runCatching {
                extractor.getTrackFormat(index).getLong(MediaFormat.KEY_DURATION)
            }.getOrDefault(duration * 1000L).takeIf { it > 0 } ?: duration * 1000L
            val videoDataRate = if (measure) walk { averageTrackBitrate(file, videoIndex, trackDuration(videoIndex)) } else null
            val audioDataRate = if (measure && audioIndex >= 0) walk { averageTrackBitrate(file, audioIndex, trackDuration(audioIndex)) } else null
            val capture = if (container.iso) runCatching { Mp4CaptureMetadata.read(file) }.getOrNull() else null
            return MediaDetails(
                "video/mp4", width, height, rotation, duration, checkedAudio, frameCount = frames.takeIf { countFrames },
                pixelAspect = mp4PixelAspect?.ratio ?: format.videoPixelAspect(sps?.pixelWidthHeightRatio ?: hevc?.pixelWidthHeightRatio ?: 1f),
                mp4PixelAspect = mp4PixelAspect, videoColor = color,
                videoBitstreamColor = bitstreamColor, avcColorInfo = avcColor, videoCodec = videoCodec,
                audioCodec = audioCodec, bitDepth = bitDepth, container = container,
                reportedFrameCount = frames,
                videoDataBitrateBps = videoDataRate, audioDataBitrateBps = audioDataRate,
                nominalFrameRate = (runCatching { format.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble() }
                    .getOrElse { format.number(MediaFormat.KEY_FRAME_RATE).toDouble() }).takeIf { it.isFinite() && it > 0 },
                videoBitrateBps = format.number(MediaFormat.KEY_BIT_RATE).takeIf { it > 0 },
                overallBitrateBps = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toIntOrNull()?.takeIf { it > 0 },
                videoHasDate = inventory.hasDate || capture?.hasDate == true || retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DATE)
                    ?.takeUnless { it.startsWith("19040101T000000") }?.isNotBlank() == true,
                videoHasLocation = capture?.hasLocation == true || !retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION).isNullOrBlank(),
            )
        } finally {
            retriever.release()
            extractor.release()
        }
    }

    fun capture(file: File, source: MediaDetails): Mp4CaptureMetadata.Capture =
        if (source.container?.iso == true) Mp4CaptureMetadata.read(file) else {
            require(!source.videoHasDate && !source.videoHasLocation)
            Mp4CaptureMetadata.Capture(0, 0, emptyList())
        }

    private fun MediaFormat.videoColor(bitstream: VideoColor?, hevc: Boolean): VideoColor {
        // Android can expose private/extended standards. They are not Media3
        // ColorSpace values and must never be fed into its GL output config.
        val raw = number(MediaFormat.KEY_COLOR_STANDARD)
        // Recover an absent platform standard only from an exact AVC VUI pair.
        // Media3's normalized BT.601 alone cannot distinguish PAL from NTSC.
        val standard = if (raw == 0) bitstream?.standard ?: 0
        else if (raw == BT709_MATRIX_WITHOUT_PRIMARIES && bitstream?.standard == MediaFormat.COLOR_STANDARD_BT709) {
            MediaFormat.COLOR_STANDARD_BT709
        } else if (!hevc) raw else raw.takeIf {
            it in setOf(MediaFormat.COLOR_STANDARD_BT709, MediaFormat.COLOR_STANDARD_BT601_PAL,
                MediaFormat.COLOR_STANDARD_BT601_NTSC, MediaFormat.COLOR_STANDARD_BT2020)
        } ?: 0
        val space = when (standard) {
            MediaFormat.COLOR_STANDARD_BT601_NTSC, MediaFormat.COLOR_STANDARD_BT601_PAL -> C.COLOR_SPACE_BT601
            0 -> bitstream?.space ?: Format.NO_VALUE
            BT709_MATRIX_WITHOUT_PRIMARIES -> C.COLOR_SPACE_BT709
            else -> standard
        }
        val range = number(MediaFormat.KEY_COLOR_RANGE).takeIf { it > 0 } ?: bitstream?.range ?: Format.NO_VALUE
        val transfer = number(MediaFormat.KEY_COLOR_TRANSFER).takeIf { it > 0 } ?: bitstream?.transfer ?: Format.NO_VALUE
        return VideoColor(standard, space, range, transfer)
    }

    private fun MediaFormat.videoPixelAspect(bitstreamAspect: Float): Float {
        val width = number("sar-width")
        val height = number("sar-height")
        return if (width > 0 && height > 0) width.toFloat() / height else bitstreamAspect
    }

    // Some MP4s describe the aspect ratio and color only in the AVC sequence parameter set.
    private fun MediaFormat.avcSps(): NalUnitUtil.SpsData? {
        val csd = getByteBuffer("csd-0")?.duplicate() ?: return null
        val sps = ByteArray(csd.remaining()).also { csd.get(it) }
        val nalOffset = 4 // MediaExtractor prefixes AVC parameter sets with 00 00 00 01.
        if (sps.size <= nalOffset || (sps[nalOffset].toInt() and 0x1f) != 7) {
            bad("Не удалось прочитать параметры H.264")
        }
        return runCatching { NalUnitUtil.parseSpsNalUnit(sps, nalOffset, sps.size) }
            .getOrElse { bad("Не удалось прочитать параметры H.264") }
    }

    private fun MediaFormat.hevcSps(): NalUnitUtil.H265SpsData {
        val csd = getByteBuffer("csd-0")?.duplicate()
            ?: bad("Не удалось прочитать параметры HEVC; глубина и цвет не подтверждены")
        val bytes = ByteArray(csd.remaining()).also { csd.get(it) }
        // Android exposes HEVC VPS/SPS/PPS together as Annex-B csd-0.
        // Accept both three- and four-byte start codes, not an assumed offset.
        fun start(from: Int): Pair<Int, Int>? {
            for (index in from until bytes.size - 2) {
                if (bytes[index] != 0.toByte() || bytes[index + 1] != 0.toByte()) continue
                if (bytes[index + 2] == 1.toByte()) return index to index + 3
                if (index + 3 < bytes.size && bytes[index + 2] == 0.toByte() && bytes[index + 3] == 1.toByte()) {
                    return index to index + 4
                }
            }
            return null
        }
        var current = start(0)
        while (current != null) {
            val offset = current.second
            val next = start(offset + 2)
            if (offset + 1 < bytes.size && ((bytes[offset].toInt() and 0xff) ushr 1) and 0x3f == 33) {
                return runCatching { NalUnitUtil.parseH265SpsNalUnit(bytes, offset, next?.first ?: bytes.size) }
                    .getOrElse { bad("Не удалось прочитать SPS HEVC; глубина и цвет не подтверждены") }
            }
            current = next
        }
        bad("В параметрах HEVC отсутствует SPS; глубина и цвет не подтверждены")
    }

    private fun vp9Profile(extractor: MediaExtractor, index: Int): Int {
        extractor.selectTrack(index)
        try {
            // The first VP9 byte contains the frame marker and profile bits.
            // MediaExtractor returns complete packets, so bound the scratch to
            // a compressed frame rather than trusting a container allocation.
            val size = extractor.sampleSize
            if (size !in 1L..16_777_216L) unsupported("Не удалось подтвердить профиль VP9")
            val packet = java.nio.ByteBuffer.allocateDirect(size.toInt())
            if (extractor.readSampleData(packet, 0) <= 0) bad("Пустой видеопакет VP9")
            val header = packet.get(0).toInt() and 255
            if (header ushr 6 != 2) bad("Некорректный заголовок VP9")
            return ((header ushr 5) and 1) + ((header ushr 3) and 2)
        } finally {
            extractor.unselectTrack(index)
        }
    }

    private fun audioTiming(extractor: MediaExtractor, index: Int): AudioTiming {
        extractor.selectTrack(index)
        try {
            if (extractor.sampleTrackIndex != index) bad("Звуковая дорожка не содержит сэмплов")
            val first = extractor.sampleTime
            var last = first
            val gaps = mutableListOf<LongRange>()
            if (first < -AUDIO_TIMING_TOLERANCE_US) bad("Некорректное начало звуковой дорожки")
            while (extractor.advance()) {
                val time = extractor.sampleTime
                if (time < last) bad("Некорректные отметки времени звука")
                if (time - last > AUDIO_TIMING_TOLERANCE_US) gaps.add(last..time)
                last = time
            }
            return AudioTiming(first..last, gaps)
        } finally {
            extractor.unselectTrack(index)
        }
    }

    private fun countVideoSamples(extractor: MediaExtractor, index: Int): Int? {
        extractor.selectTrack(index)
        try {
            var count = 0
            while (extractor.sampleTime >= 0) {
                count++
                if (!extractor.advance()) break
            }
            return count.takeIf { it > 0 }
        } finally {
            extractor.unselectTrack(index)
        }
    }

    private fun averageTrackBitrate(file: File, index: Int, durationUs: Long): Int? {
        if (index < 0 || durationUs <= 0) return null
        // A fresh extractor starts before the first sample. An earlier timing/count
        // pass may have exhausted another extractor; track selection is not a rewind.
        val packets = MediaExtractor()
        try {
            packets.setDataSource(file.path)
            packets.selectTrack(index)
            var bytes = 0L
            while (packets.sampleTrackIndex == index) {
                val size = packets.sampleSize
                if (size < 0 || bytes + size > MAX_BYTES) return null
                bytes += size
                if (!packets.advance()) break
            }
            return (bytes * 8_000_000L / durationUs).takeIf { it in 1..Int.MAX_VALUE.toLong() }?.toInt()
        } finally {
            packets.release()
        }
    }

    private fun MediaFormat.number(key: String) = runCatching { getInteger(key) }.getOrDefault(0)
    private fun bad(reason: String): Nothing = throw MediaProblem("invalid_media", reason)
    private fun unsupported(reason: String): Nothing = throw MediaProblem("unsupported_media", reason)
}
