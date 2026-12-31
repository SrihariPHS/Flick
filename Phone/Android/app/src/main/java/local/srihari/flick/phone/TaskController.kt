package local.srihari.flick.phone

import android.content.Intent
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.*

class TaskController(private val service: FlickAccessibilityService) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val gate = CancellationGate()
    private val pill = WorkPill(service, ::stop, ::voice)
    private var job: Job? = null
    private var answer: CompletableDeferred<Boolean>? = null
    private var pinned: String? = null
    private var lastResult: String? = null
    val busy get() = job?.isActive == true
    fun takeResult() = lastResult.also { lastResult = null }

    fun start(words: String) {
        clear()
        val run = gate.start()
        val started = SystemClock.elapsedRealtime()
        job = scope.launch(start = CoroutineStart.LAZY) {
            val result = try {
                withTimeout(90_000) { execute(run, words) }
            } catch (_: TimeoutCancellationException) {
                "Timed out. Nothing else will run."
            } catch (e: CancellationException) {
                throw e
            } catch (e: Blocked) {
                e.message!!
            } catch (_: java.io.IOException) {
                "Couldn’t reach the model. Check the server and key."
            } catch (_: Exception) {
                "Couldn’t verify that request. Try a shorter one."
            }
            if (gate.current(run)) {
                Log.i("FlickTiming", "requestMs=${SystemClock.elapsedRealtime() - started}")
                finish(result)
            }
        }
        job?.start()
    }

    private suspend fun execute(run: Long, words: String): String {
        show("Working…")
        val direct = Commands.parse(words)
        val model = direct == null
        val steps = direct ?: run {
            val store = ProviderConfigStore(service)
            val config = store.load()
            if (config.kind == ProviderKind.LOCAL) throw Blocked("Try “Open Settings then tap Battery” or choose a model.")
            show("Asking ${config.model}…")
            withContext(Dispatchers.IO) { Planner.plan(config, store.key(config), words) }
        }
        var result = ""
        for ((index, step) in steps.withIndex()) {
            currentCoroutineContext().ensureActive()
            if (!gate.current(run)) throw CancellationException()
            if (step is Step.Open) {
                val app = service.launchers().singleOrNull { it.title.equals(step.name, true) }
                    ?: throw Blocked("No unique, available app with that name.")
                if (model) ask("Open ${app.title}?")
                show("Opening ${app.title}…")
                if (!gate.current(run)) throw CancellationException()
                service.startActivity(app.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                awaitScreen { service.foreground()?.takeIf { it == app.packageId } }
                    ?: throw Blocked("Couldn’t confirm the app opened.")
                pinned = app.packageId
                result = "Opened ${app.title}"
                continue
            }
            val pkg = pinned ?: awaitScreen { service.foreground() }
                ?: throw Blocked("Open the app first, then use the Flick tile.")
            pinned = pkg
            val app = service.title(pkg)
            if (app.isBlank() || ActionPolicy.blocked(pkg, app)) throw Blocked("This app is private or unavailable.")
            val before = awaitScreen {
                service.inspect(pkg)?.screen?.takeIf { screen ->
                    step is Step.Read || ActionPolicy.choose(step, screen.targets) != null
                }
            } ?: throw Blocked("Check app access, the screen and the exact control name.")
            if (step is Step.Read) {
                result = before.labels.distinct().take(8).joinToString(" · ").take(270).ifBlank { "No readable labels" }
                continue
            }
            val target = ActionPolicy.choose(step, before.targets) ?: throw Blocked("No unique control.")
            val action = when (step) {
                is Step.Type -> "Type “${step.value}” in the focused empty field"
                is Step.Scroll -> if (step.down) "Scroll down" else "Scroll up"
                is Step.Tap -> "Tap " + (target.labels.joinToString(" · ").ifBlank { "unnamed button ${target.bounds}" })
                else -> error("Unsupported step")
            }
            // Every mutation waits. This also protects devices that omit touch events.
            if (ActionPolicy.needsApproval(step, model) || step is Step.Scroll) {
                ask("$app\n$action?")
                gate.approve(run, before, target)
            }
            val live = service.inspect(pkg) ?: throw Blocked("The app changed. Stopped.")
            if (!gate.dispatch(run, live.screen, target, true) { service.act(live, target, step) }) {
                throw Blocked("Control changed or unavailable. Stopped.")
            }
            show("Checking $app…")
            val observed = awaitScreen {
                service.inspect(pkg)?.screen?.takeIf { it.confirms(step, before, target) ||
                    (step is Step.Tap && it.labels != before.labels && it.labels.isNotEmpty()) }
            } ?: throw Blocked("Couldn’t verify the change. Check $app.")
            result = if (observed.confirms(step, before, target)) {
                when (step) {
                    is Step.Type -> "Text entered"
                    is Step.Scroll -> "Visible content changed"
                    else -> "Selection changed"
                }
            } else {
                val heading = observed.labels.firstOrNull { it !in before.labels }
                if (index == steps.lastIndex) "Screen changed. Check $app." else heading.orEmpty()
            }
        }
        return result
    }

    private suspend fun <T : Any> awaitScreen(read: () -> T?): T? {
        repeat(20) {
            currentCoroutineContext().ensureActive()
            read()?.let { return it }
            delay(100)
        }
        return null
    }

    private suspend fun ask(prompt: String) {
        if (prompt.length > 360) throw Blocked("Too much text to approve safely.")
        val choice = CompletableDeferred<Boolean>()
        answer = choice
        show("Needs approval", prompt) { if (answer === choice) choice.complete(it) }
        if (!choice.await()) throw Blocked("Denied")
        answer = null
    }

    private fun show(status: String, prompt: String? = null, choose: ((Boolean) -> Unit)? = null) {
        pill.render(status, prompt, choose)
        FlickNotification.showWorking(service)
    }

    fun windowChanged(pkg: String) {
        if (pinned != null && pkg.isNotEmpty() && pkg != pinned) interrupt()
    }

    fun interrupt() {
        if (busy) stop("Paused. Ask again when you’re ready.")
    }

    private fun voice() {
        interrupt()
        service.startActivity(Intent(service, MainActivity::class.java)
            .setAction(MainActivity.TALK).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    fun stop() = stop("Stopped")
    private fun stop(message: String) {
        clear()
        finish(message)
    }

    private fun clear() {
        gate.cancel()
        job?.cancel()
        answer?.cancel()
        answer = null
        pinned = null
        lastResult = null
        FlickNotification.clear(service)
        pill.dismiss()
    }

    private fun finish(result: String) {
        pinned = null
        lastResult = result
        FlickNotification.clear(service)
        pill.result(result)
    }

    fun shutdown() {
        clear()
        scope.cancel()
    }

    private class Blocked(message: String) : Exception(message)
}
