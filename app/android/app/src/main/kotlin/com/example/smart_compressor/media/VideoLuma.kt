package com.example.smart_compressor.media

import android.graphics.ImageFormat
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.SystemClock
import java.io.File
import kotlin.math.abs

/** A Surface codec can label an output limited while clipping a full-range input.
 * Validate actual YUV samples before publishing a range conversion. */
internal object VideoLuma {
    fun verifyRangeConversion(input: File, output: File, source: MediaDetails, result: MediaDetails, cancelled: () -> Boolean) {
        for (position in listOf(0L, source.durationMs / 2).distinct()) {
            val original = frame(input, source, position * 1000L, cancelled)
            val converted = frame(output, result, original.timeUs.coerceAtLeast(0), cancelled)
            val mismatch = abs(original.timeUs - converted.timeUs) > 40_000 ||
                original.luma.indices.sumOf { index ->
                    abs(converted.luma[index] - (16.0 + original.luma[index] * 219.0 / 255))
                } / original.luma.size > 5.0
            if (mismatch) unverified()
        }
    }

    private data class Sample(val timeUs: Long, val luma: IntArray)

    private fun frame(file: File, details: MediaDetails, timeUs: Long, cancelled: () -> Boolean): Sample {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(file.path)
            val index = (0 until extractor.trackCount).first {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME) == details.videoCodec
            }
            val format = extractor.getTrackFormat(index)
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            extractor.selectTrack(index)
            extractor.seekTo(timeUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val codec = MediaCodec.createDecoderByType(requireNotNull(details.videoCodec)).also { decoder = it }
            codec.configure(format, null, null, 0)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var endOfInput = false
            val deadline = SystemClock.elapsedRealtime() + 12_000
            while (SystemClock.elapsedRealtime() < deadline) {
                if (cancelled()) throw MediaProblem("cancelled", "Операция отменена")
                if (!endOfInput) {
                    val next = codec.dequeueInputBuffer(5_000)
                    if (next >= 0) {
                        val buffer = checkNotNull(codec.getInputBuffer(next))
                        val count = extractor.readSampleData(buffer, 0)
                        endOfInput = count < 0
                        codec.queueInputBuffer(next, 0, count.coerceAtLeast(0),
                            extractor.sampleTime.coerceAtLeast(0),
                            if (endOfInput) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                        if (!endOfInput) extractor.advance()
                    }
                }
                val ready = codec.dequeueOutputBuffer(info, 5_000)
                if (ready < 0) continue
                try {
                    if (info.size > 0 && info.presentationTimeUs >= timeUs - 1_000) {
                        val image = codec.getOutputImage(ready) ?: unverified()
                        return image.use { Sample(info.presentationTimeUs, sampleGrid(it, details.rotation)) }
                    }
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                } finally {
                    codec.releaseOutputBuffer(ready, false)
                }
            }
        } catch (failure: MediaProblem) {
            throw failure
        } catch (_: Exception) {
            unverified()
        } finally {
            try { decoder?.release() } finally { extractor.release() }
        }
        unverified()
    }

    private fun sampleGrid(image: Image, rotation: Int): IntArray {
        if (image.format != ImageFormat.YUV_420_888) unverified()
        val crop = image.cropRect
        val y = image.planes.first()
        val size = 16
        return IntArray(size * size) { i ->
            val column = i % size
            val row = i / size
            val (x, line) = when (rotation) {
                90 -> row to size - 1 - column
                180 -> size - 1 - column to size - 1 - row
                270 -> size - 1 - row to column
                else -> column to row
            }
            val left = crop.left + crop.width() * (2 * x + 1) / (2 * size)
            val top = crop.top + crop.height() * (2 * line + 1) / (2 * size)
            y.buffer.get(top * y.rowStride + left * y.pixelStride).toInt() and 255
        }
    }

    private fun unverified(): Nothing = throw MediaProblem("video_color_changed",
        "Уровни яркости после преобразования полного диапазона не прошли проверку. Исходник сохранён.")
}
