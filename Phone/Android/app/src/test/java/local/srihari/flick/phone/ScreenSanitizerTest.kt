package local.srihari.flick.phone

import org.junit.Assert.*
import org.junit.Test

class ScreenSanitizerTest {
    @Test fun passwordMetadataBeforeText() {
        listOf(0x81, 0x91, 0xe1, 0x12, 0x80081).forEach { assertTrue(ScreenSanitizer.password(false, it)) }
        assertTrue(ScreenSanitizer.password(true, 0))
        listOf(0x11, 0x21, 0x2, 0).forEach { assertFalse(ScreenSanitizer.password(false, it)) }
    }

    @Test fun onlyPlainRowsOfSettingsAreLeftOutInsteadOfHidingThePage() {
        assertTrue(ScreenSanitizer.leadsAway("com.android.settings", "android.widget.LinearLayout"))
        // A shown password sits next to "Copy password". Nothing on such a page may be read.
        for ((app, kind) in listOf("com.android.settings" to "android.widget.Button", "com.android.settings" to null,
            "com.android.chrome" to "android.widget.LinearLayout", "org.example.vault" to "android.widget.TextView")) {
            assertFalse(ScreenSanitizer.leadsAway(app, kind))
        }
    }
}
