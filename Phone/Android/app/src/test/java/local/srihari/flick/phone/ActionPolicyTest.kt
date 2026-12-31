package local.srihari.flick.phone

import android.content.Intent
import org.junit.Assert.*
import org.junit.Test

internal fun button(label: String? = "Send", path: String = "0") =
    Target(path, "action", "[0,0][40,40]", listOfNotNull(label), true, false, false, false, null, false)
internal fun page(target: Target) = Screen("example.notes", 1, listOf("Note"), listOf(target))

class ActionPolicyTest {
    @Test fun openingSettingsPreservesItsTask() {
        val flags = ActionPolicy.launchFlags
        assertEquals(0, flags and (Intent.FLAG_ACTIVITY_CLEAR_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP))
        assertTrue(flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
    }

    @Test fun modelBackPreservesAFilledForm() {
        val draft = button("Draft", "1").copy(field = true)
        val screen = page(draft).copy(targets = listOf(button("Navigate up"), draft))
        assertFalse(screen.leavable())
        assertNull(screen.resolve(ModelAction(kind = "back")))
    }

    @Test fun modelNavigateUpPreservesAFilledForm() {
        val draft = button("Draft", "1").copy(field = true)
        val screen = page(draft).copy(targets = listOf(button("Navigate up"), draft))
        assertNull(screen.resolve(ModelAction("e1", "tap")))
    }

    @Test fun modelCanGoUpUntilSomethingNeedsSaving() {
        val up = button("Navigate up")
        val field = button("Title", "1").copy(field = true, empty = true)
        val page = page(up).copy(targets = listOf(up, field))
        val back = ModelAction(kind = "back")
        val tap = ModelAction("e1", "tap")
        assertEquals(Step.Back, page.resolve(back)?.first)
        assertEquals(up, page.resolve(tap)?.second)
        assertNull(page.copy(targets = listOf(field)).resolve(back))
        for (work in listOf(field.copy(empty = false), button("Save", "1"), button("Discard", "1"), button("Apply", "1"))) {
            val changed = page.copy(targets = listOf(up, work))
            assertNull(changed.resolve(back))
            assertNull(changed.resolve(tap))
            assertFalse(changed.canTap(up, "Go back"))
            if (work.clickable && !work.field) assertEquals(work, changed.resolve(ModelAction("e2", "tap"))?.second)
        }
    }

    @Test fun backButtonsCannotBypassTheGuard() {
        val field = button("Draft", "1").copy(field = true)
        for (up in listOf(button("Back"), button("Go back"), button("Navigate Up"), button(null).copy(id = "app:id/navigate_up"))) {
            val screen = page(up).copy(targets = listOf(up, field))
            assertNull(up.toString(), screen.resolve(ModelAction("e1", "tap")))
        }
    }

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

    @Test fun unsubscribeNeedsApproval() {
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Details"), button("Unsubscribe")))
    }

    @Test fun saveContactNeedsApproval() {
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Save contact"), button("Save contact")))
    }

    @Test fun saveAndCloseNeedsApproval() {
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Done"), button("Save & close")))
    }

    @Test fun unsubscribeIdNeedsApproval() {
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Details"), button("Details").copy(id = "app:id/unsubscribe_button")))
    }

    @Test fun saveIdNeedsApproval() {
        assertTrue(ActionPolicy.needsApproval(Step.Tap("Details"), button("Details").copy(id = "app:id/save_button")))
    }

    @Test fun approvalCoversPhrasesAndResourceNameVariants() {
        val tap = Step.Tap("Details")
        for (label in listOf("Unsubscribe from this list", "Save and close", "Save as…", "Save draft", "Ｓａｖｅ contact",
            "Save\u200b & continue", "Place an order", "Send feedback")) {
            assertTrue(label, ActionPolicy.needsApproval(tap, button(label)))
        }
        for (id in listOf("save_button", "app:id/action_save", "app:id/UNSUBSCRIBE_BUTTON", "app:id/unsubscribeButton",
            "app:id/saveContact", "app:id/buttonSave")) {
            val target = button("Details").copy(id = id)
            assertTrue(id, ActionPolicy.needsApproval(tap, target))
            assertNull(id, ActionPolicy.rememberKind(button("Send").copy(id = id)))
        }
    }

    @Test fun openingSavedItemsAndSortingDoNotAsk() {
        for (name in listOf("Saved items", "Deleted folder", "Order by", "Order by date", "Battery saver", "Unsubscribed")) {
            assertFalse(name, ActionPolicy.needsApproval(Step.Tap(name), button(name).copy(id = name.replace(' ', '_'))))
        }
    }

    @Test fun saveActionsAlsoKeepAnUnfinishedPageOpen() {
        val up = button("Navigate up")
        for (save in listOf(button("Save contact"), button("Save & close"), button("Finish").copy(id = "app:id/save_button"),
            button("Finish").copy(id = "app:id/action_save"))) {
            assertFalse(page(up).copy(targets = listOf(up, save)).leavable())
        }
        assertTrue(page(up).copy(targets = listOf(up, button("Saved items"))).leavable())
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
        assertFalse(ActionPolicy.needsApproval(Step.Type("hello"), ordinary))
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
