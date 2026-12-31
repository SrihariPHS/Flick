package local.srihari.flick.phone

import org.junit.Assert.*
import org.junit.Test

class ScreenSanitizerTest {
    @Test fun passwordMetadataBeforeText() {
        listOf(0x81, 0x91, 0xe1, 0x12, 0x80081).forEach { assertTrue(ScreenSanitizer.password(false, it)) }
        assertTrue(ScreenSanitizer.password(true, 0))
        listOf(0x11, 0x21, 0x2, 0).forEach { assertFalse(ScreenSanitizer.password(false, it)) }
    }
}
