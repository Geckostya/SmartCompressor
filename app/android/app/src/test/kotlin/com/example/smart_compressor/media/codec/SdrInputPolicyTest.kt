package com.example.smart_compressor.media.codec

import androidx.media3.common.C
import org.junit.Assert.assertThrows
import org.junit.Test

class SdrInputPolicyTest {
    @Test fun sdrAndAbsentMetadataDoNotRequestConversion() {
        SdrInputPolicy.check(C.COLOR_SPACE_BT709, C.COLOR_TRANSFER_SDR, false)
        SdrInputPolicy.check(null, null, false)
    }

    @Test fun hdrAndWideColorNeedAnExplicitMode() {
        for ((space, transfer) in listOf(
            C.COLOR_SPACE_BT2020 to C.COLOR_TRANSFER_SDR,
            C.COLOR_SPACE_BT709 to C.COLOR_TRANSFER_ST2084,
            C.COLOR_SPACE_BT709 to C.COLOR_TRANSFER_HLG,
        )) {
            assertThrows(HdrInputRequiresChoice::class.java) {
                SdrInputPolicy.check(space, transfer, false)
            }
        }
    }

    @Test fun codecToneMappingCannotBypassAnUnspecifiedInputColor() {
        assertThrows(HdrInputRequiresChoice::class.java) {
            SdrInputPolicy.check(null, null, true)
        }
    }
}
