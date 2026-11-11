package com.example.smart_compressor.media.codec

import android.content.Context
import androidx.media3.common.ColorInfo
import androidx.media3.common.DebugViewProvider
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
internal fun platformColorFrameProcessor(color: ColorInfo): VideoFrameProcessor.Factory {
    val delegate = DefaultVideoFrameProcessor.Factory.Builder().build()
    return object : VideoFrameProcessor.Factory {
        override fun create(
            context: Context,
            debugViewProvider: DebugViewProvider,
            outputColorInfo: ColorInfo,
            renderFramesAutomatically: Boolean,
            listenerExecutor: Executor,
            listener: VideoFrameProcessor.Listener,
        ): VideoFrameProcessor = delegate.create(
            context, debugViewProvider, color, renderFramesAutomatically, listenerExecutor, listener,
        )
    }
}

internal fun platformColorEncoder(delegate: Codec.EncoderFactory, color: ColorInfo): Codec.EncoderFactory =
    object : Codec.EncoderFactory by delegate {
        // Java default methods can bypass the delegate and permit transmuxing.
        // A color output override always requires processing every video frame.
        override fun videoNeedsEncoding(): Boolean = true
        override fun audioNeedsEncoding(): Boolean = delegate.audioNeedsEncoding()
        override fun createForVideoEncoding(format: Format): Codec =
            delegate.createForVideoEncoding(format.buildUpon().setColorInfo(color).build())
    }
