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
    private var answer: CompletableDeferred<Approval>? = null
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
                withTimeout(120_000) { execute(run, words) }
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
        if (direct != null) return executeDirect(run, words, direct)
        val store = ProviderConfigStore(service)
        val config = store.load()
        if (config.kind == ProviderKind.LOCAL) {
            throw Blocked("Choose a model server in Settings, or use a short command such as “open Clock”.")
        }
        return executeModel(run, words, config, store.key(config))
    }

    private suspend fun executeDirect(run: Long, words: String, steps: List<Step>): String {
        var result = ""
        for ((index, step) in steps.withIndex()) {
            currentCoroutineContext().ensureActive()
            if (!gate.current(run)) throw CancellationException()
            if (step is Step.Open) {
                val app = service.launchers().singleOrNull { it.title.equals(step.name, true) }
                    ?: throw Blocked("No unique, available app with that name.")
                show("Opening ${app.title}…")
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
            if (step is Step.Read) {
                val screen = awaitScreen { service.inspect(pkg)?.screen }
                    ?: throw Blocked("Couldn’t read the app screen.")
                result = readable(screen)
                continue
            }
            val before = awaitScreen { service.inspect(pkg)?.screen?.takeIf { ActionPolicy.choose(step, it.targets) != null } }
                ?: throw Blocked("Check app access, the screen and the exact control name.")
            val target = ActionPolicy.choose(step, before.targets) ?: throw Blocked("No unique control.")
            result = act(run, pkg, app, step, target, before, index == steps.lastIndex)
        }
        return result
    }

    /** The model receives fresh visible controls and gets one action at a time. */
    private suspend fun executeModel(run: Long, words: String, config: ProviderConfig, key: String): String {
        var pkg = awaitScreen { service.foreground() }
        var screen = pkg?.let { awaitScreen { service.inspect(it)?.screen } }
        var last = ""
        repeat(24) {
            currentCoroutineContext().ensureActive()
            if (!gate.current(run)) throw CancellationException()
            val app = pkg?.let(service::title).orEmpty()
            show("Asking ${config.model}…")
            val decision = withContext(Dispatchers.IO) {
                Planner.decide(config, key, words, app, screen, last) {
                    scope.launch { if (gate.current(run) && busy && answer == null) show("Reading reply…") }
                }
            }
            when (decision.tool) {
                "open" -> {
                    val launch = service.launchers().singleOrNull { it.title.equals(decision.app, true) }
                        ?: throw Blocked("No unique, available app named “${decision.app}”.")
                    show("Opening ${launch.title}…")
                    service.startActivity(launch.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    pkg = awaitScreen { service.foreground()?.takeIf { it == launch.packageId } }
                        ?: throw Blocked("Couldn’t confirm ${launch.title} opened.")
                    pinned = pkg
                    screen = awaitScreen { service.inspect(pkg!!)?.screen }
                    last = "opened ${launch.title}"
                }
                "read" -> {
                    pkg = pkg ?: awaitScreen { service.foreground() }
                    if (pkg == null) throw Blocked("Open the app you want Flick to use first.")
                    screen = awaitScreen { service.inspect(pkg!!)?.screen }
                        ?: throw Blocked("This app is private or its screen is unavailable.")
                    last = "read ${screen!!.targets.size} visible controls"
                }
                "act" -> {
                    val action = decision.actions.firstOrNull() ?: throw Blocked("The model returned no action.")
                    if (action.kind == "back") {
                        if (!service.back()) throw Blocked("The app would not go back.")
                        screen = awaitScreen { pkg?.let { service.inspect(it)?.screen } }
                            ?: throw Blocked("Couldn’t read the screen after going back.")
                        last = "went back and read the new screen"
                        return@repeat
                    }
                    pkg = pkg ?: awaitScreen { service.foreground() }
                    if (pkg == null) throw Blocked("Open the app you want Flick to use first.")
                    val before = awaitScreen { service.inspect(pkg!!)?.screen }
                        ?: throw Blocked("This app is private or its screen is unavailable.")
                    val step = when (action.kind) {
                        "tap", "click", "press" -> Step.TapId(action.key)
                        "type", "set_text" -> Step.TypeAt(action.key, action.text)
                        "scroll" -> Step.Scroll(action.direction != "up")
                        else -> throw Blocked("The model proposed an unsupported action.")
                    }
                    val target = if (step is Step.Scroll) before.targets.firstOrNull {
                        if (step.down) it.forward else it.backward
                    } else ActionPolicy.choose(step, before.targets)
                    if (target == null) throw Blocked("The model chose a control that is no longer visible.")
                    val appName = service.title(pkg!!).ifBlank { throw Blocked("This app is unavailable.") }
                    val observedText = act(run, pkg!!, appName, step, target, before, false)
                    screen = awaitScreen { service.inspect(pkg!!)?.screen }
                    last = observedText
                }
                "done" -> {
                    if (last.isBlank()) throw Blocked("The model said done before Flick saw a result.")
                    return decision.reply.ifBlank { "Done. $last" }.take(300)
                }
                "blocked", "ask" -> throw Blocked(decision.reply.ifBlank { "The model could not safely finish this request." }.take(300))
                else -> throw Blocked("The model returned an unknown tool.")
            }
        }
        throw Blocked("The model took too many steps without a verified result.")
    }

    private suspend fun act(run: Long, pkg: String, app: String, step: Step, target: Target, before: Screen, last: Boolean): String {
        val action = when (step) {
            is Step.Type -> "Type “${step.value}” in the focused field"
            is Step.TypeAt -> "Type “${step.value}” in the focused field"
            is Step.Scroll -> if (step.down) "Scroll down" else "Scroll up"
            is Step.Tap, is Step.TapId -> "Tap " + target.labels.joinToString(" · ").ifBlank { "unnamed control" }
            else -> "Act"
        }
        val approvals = service.getSharedPreferences("approvals", 0)
        val kind = ActionPolicy.rememberKind(target)
        val needsGate = ActionPolicy.needsApproval(step, target) &&
            (kind == null || !approvals.getBoolean("$pkg/$kind", false))
        var remember = false
        if (needsGate) {
            remember = ask("$app\n$action?", kind) == Approval.ALWAYS
            gate.approve(run, before, target)
        }
        val live = service.inspect(pkg)?.takeIf { it.screen == before }
            ?: throw Blocked("The app changed. Stopped.")
        if (!gate.dispatch(run, live.screen, target, needsGate) { service.act(live, target, step) }) {
            throw Blocked("Control changed or unavailable. Stopped.")
        }
        if (remember && kind != null) approvals.edit().putBoolean("$pkg/$kind", true).apply()
        show("Checking $app…")
        val observed = awaitScreen { service.inspect(pkg)?.screen?.takeIf {
            it.confirms(step, before, target) || it.labels != before.labels
        } } ?: throw Blocked("Couldn’t verify the change. Check $app.")
        return if (observed.confirms(step, before, target)) {
            when (step) {
                is Step.Type, is Step.TypeAt -> "Text entered"
                is Step.Scroll -> "Visible content changed"
                else -> "Selection changed"
            }
        } else if (last) {
            "Screen changed. Check $app."
        } else {
            "Screen changed and was read again"
        }
    }

    private fun readable(screen: Screen) = screen.labels.distinct().take(8).joinToString(" · ").take(270).ifBlank { "No readable labels" }

    private suspend fun <T : Any> awaitScreen(read: () -> T?): T? {
        repeat(30) {
            currentCoroutineContext().ensureActive()
            read()?.let { return it }
            delay(100)
        }
        return null
    }

    private suspend fun ask(prompt: String, kind: String? = null): Approval {
        if (prompt.length > 360) throw Blocked("Too much text to approve safely.")
        val choice = CompletableDeferred<Approval>()
        answer = choice
        pill.render("Needs approval", prompt, { if (answer === choice) choice.complete(it) }, kind)
        val selected = choice.await()
        answer = null
        if (selected == Approval.DENY) throw Blocked("Denied")
        return selected
    }

    private fun show(status: String) {
        pill.render(status)
        FlickNotification.showWorking(service)
    }

    fun windowChanged(pkg: String) {
        if (pinned != null && pkg.isNotEmpty() && pkg != pinned && !transientSurface(pkg)) interrupt()
    }

    private fun transientSurface(pkg: String) = pkg == service.packageName || pkg == "com.android.systemui" ||
        pkg.contains("inputmethod", true) || pkg.contains("keyboard", true)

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
