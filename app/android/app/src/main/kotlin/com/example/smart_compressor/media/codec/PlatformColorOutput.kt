package com.example.smart_compressor.media.codec

import android.content.Context
import androidx.media3.common.ColorInfo
import androidx.media3.common.DebugViewProvider
import androidx.media3.common.FrameInfo
import androidx.media3.common.Effect
import androidx.media3.common.Format
import androidx.media3.common.VideoFrameProcessor
import androidx.media3.effect.DefaultVideoFrameProcessor
import androidx.media3.transformer.Codec
import java.util.concurrent.Executor

/**
 * The decoder keeps its real input color. Both the frame processor and encoder
 * receive the platform output interpretation, so pixels are processed for the
 * requested output instead of merely relabeling the encoded bitstream.
 */
internal fun platformColorFrameProcessor(color: ColorInfo?, preserveSourcePixels: Boolean = false): VideoFrameProcessor.Factory {
    val delegate = DefaultVideoFrameProcessor.Factory.Builder().build()
    return object : VideoFrameProcessor.Factory {
        override fun create(
            context: Context,
            debugViewProvider: DebugViewProvider,
            outputColorInfo: ColorInfo,
            renderFramesAutomatically: Boolean,
            listenerExecutor: Executor,
            listener: VideoFrameProcessor.Listener,
        ): VideoFrameProcessor {
            val processor = delegate.create(
                context, debugViewProvider, color ?: outputColorInfo, renderFramesAutomatically, listenerExecutor, listener,
            )
            if (!preserveSourcePixels) return processor
            return object : VideoFrameProcessor by processor {
                override fun registerInputStream(inputType: Int, effects: List<Effect>, frameInfo: FrameInfo) {
                    // Keep the encoded pixel grid. The caller restores exact pasp
                    // (inverted for a quarter-turn) before validating/publishing.
                    // This avoids Media3 baking SAR into rounded dimensions.
                    processor.registerInputStream(inputType, effects,
                        FrameInfo.Builder(frameInfo).setPixelWidthHeightRatio(1f).build())
                }
            }
        }
    }
}

internal fun platformColorEncoder(delegate: Codec.EncoderFactory, color: ColorInfo): Codec.EncoderFactory =
    object : Codec.EncoderFactory by delegate {
        // Java default methods can bypass the delegate and permit transmuxing.
        // A color output override always requires processing every video frame.
        override fun videoNeedsEncoding(): Boolean = true
        override fun audioNeedsEncoding(): Boolean = delegate.audioNeedsEncoding()
        override fun createForVideoEncoding(format: Format): Codec =
            delegate.createForVideoEncoding(format.buildUpon().setColorInfo(color).build()).also { codec ->
                android.util.Log.d("SmartCompressor", "Encoder geometry requested=${format.width}x${format.height} configured=${codec.configurationFormat.width}x${codec.configurationFormat.height}")
            }
    }
