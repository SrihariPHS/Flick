package local.srihari.flick.phone

import org.junit.Assert.*
import org.junit.Test

internal fun button(label: String? = "Send", path: String = "0") =
    Target(path, "action", "[0,0][40,40]", listOfNotNull(label), true, false, false, false, null, false)
internal fun page(target: Target) = Screen("example.notes", 1, listOf("Note"), listOf(target))

class ActionPolicyTest {
    @Test fun plainAndMessyEnglish() {
        listOf("open Settings", "Hey Flick, um, could you open Settings?", "okay flick, please launch Settings.").forEach {
            assertEquals(listOf(Step.Open("Settings")), Commands.parse(it))
        }
        assertEquals(listOf(Step.Open("Settings"), Step.Tap("Battery")),
            Commands.parse("open Settings, and then click on Battery"))
        assertTrue(Commands.stop("hey Flick, stop now!"))
        assertFalse(Commands.stop("type stop"))
    }

    @Test fun textStaysLiteral() {
        assertEquals(listOf(Step.Type("Never then tap Send")), Commands.parse("type Never then tap Send"))
        listOf("reopen Settings", "Don't tap Send", "type X\nSubmit", "tap ", "scroll maybe",
            "tap " + "x".repeat(600), "tap a then ".repeat(7) + "tap b").forEach { assertNull(Commands.parse(it)) }
    }

    @Test fun gateActualControlEvenWhenWordsSoundHarmless() {
        listOf("Send", "Post", "Pay", "Delete", "Submit", "Continue", "OK", "Go", "✓", null).forEach {
            val target = button(it).copy(labels = listOfNotNull(it, if (it == null) null else "Continue"))
            val step = Step.Tap(if (it == null) "unnamed button" else "Continue")
            assertEquals(target, ActionPolicy.choose(step, listOf(target)))
            assertTrue(ActionPolicy.needsApproval(step, target))
        }
        listOf("Schedule send", "Confirm and pay", "Place your order", "Move to bin", "Don’t save", "Call",
            "Install", "Grant access", "Change account", "Remove", "YES", "Discard", "Sign out", "Forward",
            "Clear browsing data", "Factory reset", "Leave group", "Uninstall", "Publish", "Delete forever").forEach {
            assertTrue(it, ActionPolicy.needsApproval(Step.Tap("Details"), button(it)))
        }
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Details"), button("Details").copy(id = "x:id/send_button")))
        assertNull(ActionPolicy.rememberKind(button("Pay")))
        assertEquals("send", ActionPolicy.rememberKind(button("Send")))
    }

    @Test fun noGuessingWithDuplicatesOrPartialMatches() {
        assertNull(ActionPolicy.choose(Step.Tap("Send"), listOf(button(), button(path = "1"))))
        assertNull(ActionPolicy.choose(Step.Tap("Send"), listOf(button("Send money"))))
        assertNull(ActionPolicy.choose(Step.Tap("Send"), listOf(button().copy(clickable = false))))
        assertNull(ActionPolicy.choose(Step.Type("hi"), listOf(button())))
        assertNull(ActionPolicy.choose(Step.Scroll(true), listOf(button().copy(backward = true))))
    }

    @Test fun ordinaryControlsDoNotAskButConsequencesDo() {
        val ordinary = button("Battery")
        val send = button("Send")
        assertFalse(ActionPolicy.needsApproval(Step.Tap("Battery"), ordinary))
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Send"), send))
        assertFalse(ActionPolicy.needsApproval(Step.TypeAt("t0", "hello"), ordinary))
        assertTrue(ActionPolicy.needsApproval(Step.Tap("unnamed button"), ordinary.copy(labels = emptyList())))
    }

    @Test fun permissionsAndPrivateApps() {
        listOf("com.android.permissioncontroller", "com.google.android.permissioncontroller", "org.bitwarden", "com.bank",
            "com.revolut", "com.paypal", "com.android.systemui", "com.dashlane", "android", "").forEach {
            assertTrue(it, ActionPolicy.blocked(it, "App"))
        }
        assertTrue(ActionPolicy.blocked("org.example", "Banking"))
        assertTrue(ActionPolicy.protectedLabel("Allow Maps to access this device?"))
        assertFalse(ActionPolicy.blocked("com.android.settings", "Settings"))
    }

    @Test fun readBackMustProveResult() {
        val toggle = button().copy(checked = false)
        val a = page(toggle)
        assertFalse(a.confirms(Step.Tap("Send"), a, toggle))
        assertFalse(a.copy(labels = listOf("Toast")).confirms(Step.Tap("Send"), a, toggle))
        assertTrue(page(toggle.copy(checked = true)).confirms(Step.Tap("Send"), a, toggle))
        assertFalse(page(button("hello")).copy(packageId = "other").confirms(Step.Type("hello"), a, toggle))
        assertTrue(page(button("hello")).confirms(Step.Type("hello"), a, toggle))
    }
}
