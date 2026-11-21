/*
 * SPS traversal adapted from AndroidX Media3 NalUnitUtil (1.4.1).
 * Copyright (C) 2016 The Android Open Source Project
 * Licensed under the Apache License, Version 2.0:
 * https://www.apache.org/licenses/LICENSE-2.0
 * Unless required by applicable law or agreed to in writing, distributed on an
 * AS IS BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, express or implied.
 */
package com.example.smart_compressor.media

import androidx.media3.container.ParsableNalUnitBitArray

/** Exact ISO VUI fields, before Media3 merges PAL and NTSC into one BT.601. */
internal data class AvcColorInfo(val primaries: Int, val transfer: Int, val matrix: Int, val fullRange: Boolean) {
    val androidStandard: Int get() = when {
        primaries == 1 && matrix == 1 -> 1 // BT.709
        primaries == 5 && matrix in 5..6 -> 2 // BT.601 PAL / BT.470 BG
        primaries == 6 && matrix in 5..6 -> 4 // BT.601 NTSC / SMPTE 170M
        primaries == 9 && matrix in 9..10 -> 6 // BT.2020; HDR/wide-color guard still applies
        else -> 0 // No guess from resolution, frame rate, or the merged colorSpace.
    }

    // H.273 tables 3/4: transfers 1/6 and matrices 5/6 are functionally identical.
    // Primaries 5/6 are NOT equivalent and remain strictly distinct.
    fun preservedBy(other: AvcColorInfo): Boolean = primaries == other.primaries && (matrix == other.matrix || matrix in 5..6 && other.matrix in 5..6) &&
        fullRange == other.fullRange && (transfer == other.transfer || transfer in setOf(1, 6) && other.transfer in setOf(1, 6))

    companion object {
        /** Only csd-0, bounded to 64 KiB. A malformed/absent description is never a PAL assertion. */
        fun read(bytes: ByteArray): AvcColorInfo? = runCatching {
            require(bytes.size in 5..65536)
            val offset = when {
                bytes.take(4) == listOf<Byte>(0, 0, 0, 1) -> 4
                bytes.take(3) == listOf<Byte>(0, 0, 1) -> 3
                else -> error("Missing Annex-B prefix")
            }
            require(bytes[offset].toInt() and 31 == 7)
            val b = ParsableNalUnitBitArray(bytes, offset + 1, bytes.size)
            val profile = b.readBits(8)
            b.skipBits(16) // constraint flags, level
            b.readUnsignedExpGolombCodedInt() // SPS id
            if (profile in setOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)) {
                val chroma = b.readUnsignedExpGolombCodedInt()
                require(chroma in 0..3)
                if (chroma == 3) b.skipBit()
                b.readUnsignedExpGolombCodedInt(); b.readUnsignedExpGolombCodedInt()
                b.skipBit()
                if (b.readBit()) repeat(if (chroma == 3) 12 else 8) { index ->
                    if (b.readBit()) {
                        var last = 8; var next = 8
                        repeat(if (index < 6) 16 else 64) {
                            if (next != 0) next = (last + b.readSignedExpGolombCodedInt() + 256) % 256
                            if (next != 0) last = next
                        }
                    }
                }
            }
            b.readUnsignedExpGolombCodedInt()
            when (b.readUnsignedExpGolombCodedInt()) {
                0 -> b.readUnsignedExpGolombCodedInt()
                1 -> {
                    b.skipBit(); b.readSignedExpGolombCodedInt(); b.readSignedExpGolombCodedInt()
                    val cycle = b.readUnsignedExpGolombCodedInt(); require(cycle in 0..255)
                    repeat(cycle) { b.readSignedExpGolombCodedInt() }
                }
                2 -> Unit
                else -> error("Invalid picture order count")
            }
            b.readUnsignedExpGolombCodedInt(); b.skipBit()
            b.readUnsignedExpGolombCodedInt(); b.readUnsignedExpGolombCodedInt()
            if (!b.readBit()) b.skipBit()
            b.skipBit()
            if (b.readBit()) repeat(4) { b.readUnsignedExpGolombCodedInt() }
            if (!b.readBit()) return null // no VUI
            if (b.readBit() && b.readBits(8) == 255) b.skipBits(32)
            if (b.readBit()) b.skipBit()
            if (!b.readBit()) return null // no video signal type
            b.skipBits(3)
            val full = b.readBit()
            if (!b.readBit()) return null // no color description
            AvcColorInfo(b.readBits(8), b.readBits(8), b.readBits(8), full)
        }.getOrNull()
    }
}
