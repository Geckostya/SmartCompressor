package com.example.smart_compressor.media.codec

import androidx.media3.common.C

internal class HdrInputRequiresChoice : IllegalArgumentException(
    "HDR требует отдельного режима и явного выбора потерь. Неявное HDR→SDR отключено.",
)

/** The current route has no HDR-loss consent. Guard actual decoder input too:
 * Media3 KEEP_HDR may choose codec tone mapping or a GL tone-mapping fallback. */
internal object SdrInputPolicy {
    fun check(colorSpace: Int?, transfer: Int?, requestSdrToneMapping: Boolean) {
        if (requestSdrToneMapping || colorSpace == C.COLOR_SPACE_BT2020 ||
            transfer == C.COLOR_TRANSFER_ST2084 || transfer == C.COLOR_TRANSFER_HLG
        ) throw HdrInputRequiresChoice()
    }
}
