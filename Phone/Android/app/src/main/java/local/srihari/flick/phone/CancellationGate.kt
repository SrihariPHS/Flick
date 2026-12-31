package local.srihari.flick.phone

/** Accessed only on the main looper. A delayed callback from an old run can never act. */
class CancellationGate {
    private var generation = 0L
    private var pending: Pair<Screen, Target>? = null
    fun start(): Long {
        cancel()
        return generation
    }
    fun cancel() {
        generation++
        pending = null
    }
    fun current(run: Long) = generation == run
    fun approve(run: Long, screen: Screen, target: Target) {
        if (current(run)) pending = screen to target
    }
    fun dispatch(run: Long, screen: Screen, target: Target, approval: Boolean, action: () -> Boolean): Boolean {
        if (!current(run)) return false
        val authorized = !approval || pending == screen to target
        pending = null
        return authorized && target in screen.targets && action()
    }
}
