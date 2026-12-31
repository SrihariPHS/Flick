package local.srihari.flick.phone

import org.junit.Assert.*
import org.junit.Test

class CancellationGateTest {
    private val gate = CancellationGate()
    private val send = button()
    private val screen = page(send)
    private var touches = 0
    private fun tap(run: Long, snapshot: Screen = screen) =
        gate.dispatch(run, snapshot, send, true) { touches++; true }

    @Test fun stopBetweenTwoActionsInvalidatesEvenApprovedCallback() {
        val run = gate.start()
        gate.approve(run, screen, send)
        assertTrue(tap(run))
        gate.approve(run, screen, send)
        val delayed = { tap(run) }
        gate.cancel()
        gate.start()
        assertFalse(delayed())
        assertEquals(1, touches)
    }

    @Test fun oldAnswersAndDoublePressesNeverTouch() {
        val old = gate.start()
        val run = gate.start()
        gate.approve(old, screen, send)
        assertFalse(tap(run))
        gate.approve(run, screen, send)
        assertTrue(tap(run))
        assertFalse(tap(run))
        assertEquals(1, touches)
    }

    @Test fun verifyIdentityAndScreenAgainAtDispatch() {
        val run = gate.start()
        listOf(screen.copy(packageId = "other"), screen.copy(window = 2), screen.copy(labels = listOf("different recipient")),
            page(send.copy(bounds = "moved")), page(button("Delete")), page(send.copy(id = "other"))).forEach {
            gate.approve(run, screen, send)
            assertFalse(tap(run, it))
            assertFalse(tap(run))
        }
        assertEquals(0, touches)
    }
}
