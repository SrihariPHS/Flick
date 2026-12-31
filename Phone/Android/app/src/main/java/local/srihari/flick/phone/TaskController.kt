package local.srihari.flick.phone

import android.content.Intent
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.*

class TaskController(private val service: FlickAccessibilityService) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val gate = CancellationGate()
    private val pill = WorkPill(service, ::stop, ::voice, ::interrupt)
    private var started = 0L
    private var job: Job? = null
    private var answer: CompletableDeferred<Approval>? = null
    private var pinned: String? = null
    private var lastResult: String? = null
    val busy get() = job?.isActive == true
    fun takeResult() = lastResult.also { lastResult = null; pill.dismiss() }

    fun start(words: String) {
        clear()
        val run = gate.start()
        started = SystemClock.elapsedRealtime()
        job = scope.launch(start = CoroutineStart.LAZY) {
            val result = try {
                withTimeout(120_000) { execute(run, words) }
            } catch (_: TimeoutCancellationException) {
                "Timed out. Nothing else will run."
            } catch (e: CancellationException) {
                throw e
            } catch (e: Blocked) {
                e.message!!
            } catch (_: java.net.SocketTimeoutException) {
                "The model took too long to reply."
            } catch (_: java.io.IOException) {
                "Couldn’t reach the model. Check the server and key."
            } catch (_: Exception) {
                "Couldn’t verify that request. Try a shorter one."
            }
            if (gate.current(run)) {
                finish(result)
            }
        }
        job?.start()
    }

    private suspend fun execute(run: Long, words: String): String {
        show("Working…")
        FlickNotification.showWorking(service)
        val apps = service.launchers()
        val direct = Commands.parse(words)
        val opening = direct?.firstOrNull() as? Step.Open
        if (direct != null && (opening == null || apps.any { it.title.equals(opening.name, true) })) {
            return executeDirect(run, direct)
        }
        val store = ProviderConfigStore(service)
        val config = store.load()
        if (config.kind == ProviderKind.LOCAL) {
            throw Blocked("Try “Open Settings then tap Battery” or choose a model in Settings.")
        }
        val key = withContext(Dispatchers.IO) { store.key(config) }
        return executeModel(run, words, config, key)
    }

    private suspend fun open(name: String): Launch {
        val app = service.launchers().singleOrNull { it.title.equals(name, true) }
            ?: throw Blocked("No unique app with that name.")
        show("Opening ${app.title}…")
        pinned = null
        currentCoroutineContext().ensureActive()
        service.startActivity(app.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        awaitScreen { service.foreground()?.takeIf { it == app.packageId } }
            ?: throw Blocked("Couldn’t confirm the app opened.")
        pinned = app.packageId
        return app
    }

    private suspend fun read(pkg: String): Screen = awaitScreen {
        service.inspect(pkg)?.screen?.takeIf { it.labels.isNotEmpty() || it.targets.isNotEmpty() }
    } ?: throw Blocked("Can’t read this screen. Check app access in Flick settings.")

    private suspend fun stable(initial: Screen): Screen {
        var previous = initial
        repeat(5) {
            delay(100)
            val next = service.inspect(initial.packageId)?.screen ?: return@repeat
            if (previous == next) return next
            previous = next
        }
        return previous
    }

    private suspend fun executeDirect(run: Long, steps: List<Step>): String {
        var result = ""
        for (step in steps) {
            currentCoroutineContext().ensureActive()
            if (step is Step.Open) {
                result = "Opened ${open(step.name).title}"
                continue
            }
            val pkg = pinned ?: awaitScreen { service.foreground() }
                ?: throw Blocked("Open the app first, then use the Flick tile.")
            pinned = pkg
            if (step == Step.Read) {
                result = readable(read(pkg))
                continue
            }
            if (step == Step.Back) {
                back(run, read(pkg))
                result = "Screen changed"
                continue
            }
            val before = awaitScreen { service.inspect(pkg)?.screen?.takeIf { ActionPolicy.choose(step, it.targets) != null } }
                ?: throw Blocked("Check app access and the exact control name.")
            val target = ActionPolicy.choose(step, before.targets) ?: throw Blocked("No unique control.")
            val after = act(run, step, target, before)
            result = when {
                !after.confirms(step, before, target) -> "Screen changed. Check ${service.title(pkg)}."
                step is Step.Type -> "Text entered"
                step is Step.Scroll -> "Visible content changed"
                else -> "Selection changed"
            }
        }
        return result
    }

    private suspend fun executeModel(run: Long, words: String, config: ProviderConfig, key: String): String {
        // Never send the previous app to a model just because it was under the composer.
        // Ask the model for open/read first, unless the request names a single app.
        val mentioned = service.launchers().filter { app ->
            Regex("(?i)(?<!\\w)${Regex.escape(app.title)}(?!\\w)").containsMatchIn(words)
        }
        var screen: Screen? = null
        var last = "Choose open for a named app, read for the current app."
        val named = mentioned.singleOrNull()
        if (named != null) {
            val current = awaitScreen { service.foreground() }
            if (current != named.packageId) open(named.title)
            pinned = named.packageId
            screen = read(named.packageId)
            last = "Already in ${named.title}"
        }
        var repeats = 0
        var previous: ModelDecision? = null
        var acted = false
        val protectedTaps = mutableSetOf<Pair<String, Target>>()
        repeat(14) {
            currentCoroutineContext().ensureActive()
            // The first tree may still contain the outgoing activity during a transition.
            val shown = screen?.let { stable(it) }
            val app = shown?.let { service.title(it.packageId) }.orEmpty()
            if (shown != null) {
                val destination = ActionPolicy.selectedDestination(words, app, shown)
                if (destination != null && service.inspect(shown.packageId)?.screen == shown) return "$app · $destination"
            }
            show(if (app.isEmpty()) "Thinking…" else "Looking at $app…")
            val decision = withContext(Dispatchers.IO) {
                Planner.decide(config, key, words, app, shown, last) {
                    scope.launch { if (gate.current(run) && busy && answer == null) show("Reading reply…") }
                }
            }
            if (BuildConfig.DEBUG) Log.i("FlickTiming", "modelTool=${decision.tool}")
            if (shown != null && service.inspect(shown.packageId)?.screen != shown) {
                // Drop all proposed actions on a stale observation, including Back.
                screen = read(shown.packageId)
                last = "View changed. Choose from the latest controls only."
                return@repeat
            }
            if (decision == previous && ++repeats >= 2) throw Blocked("The model repeated itself. Stopped.")
            if (decision != previous) repeats = 0
            previous = decision
            when (decision.tool) {
                "open" -> {
                    val launch = service.launchers().singleOrNull { it.title.equals(decision.app, true) }
                        ?: throw Blocked("No matching app.")
                    if (launch.packageId != shown?.packageId) {
                        if (mentioned.none { it.packageId == launch.packageId }) ask("Open ${launch.title} and share its screen text?")
                        open(launch.title)
                    }
                    screen = read(launch.packageId)
                    last = "Already in ${launch.title}. Use the visible controls."
                }
                "read" -> {
                    val pkg = pinned ?: awaitScreen { service.foreground() } ?: throw Blocked("No app in front.")
                    pinned = pkg
                    screen = read(pkg)
                    last = "Screen refreshed. Use the visible controls or finish."
                }
                "act" -> {
                    if (shown == null) {
                        last = "Read the screen first."
                        return@repeat
                    }
                    // Validate the whole batch against the issued IDs. Discard its tail
                    // once the view changes, even if an ID happens to exist again.
                    val steps = decision.actions.map { action ->
                        if (action.kind == "back") Step.Back to null
                        else shown.resolve(action, words) ?: throw Blocked("That control or action isn’t available.")
                    }
                    for ((step, target) in steps) {
                        if (target != null && step is Step.Tap && !ActionPolicy.matchesNavigation(words, shown, target)) {
                            last = "Different button. Choose the requested label from the new screen."
                            return@repeat
                        }
                        if (target != null && ActionPolicy.needsApproval(step, target) &&
                            !protectedTaps.add(shown.packageId to target)) throw Blocked("Already tried that action. Check $app.")
                        if (step is Step.Type && !words.contains(step.value, true)) ask("Type “${step.value}” in $app?")
                        val after = if (target == null) back(run, shown) else act(run, step, target, shown)
                        acted = true
                        last = when (step) {
                            is Step.Tap -> "Tapped ${step.label.take(90)}"
                            is Step.Type -> "Entered text"
                            is Step.Scroll -> "Scrolled"
                            else -> "Went back"
                        }
                        last += ". New text: " + after.labels.filterNot(shown.labels::contains).joinToString(" · ").take(140)
                        screen = after
                        if (after != shown) break
                    }
                }
                "done" -> {
                    val live = shown?.let { service.inspect(it.packageId)?.screen }
                    if (live == null || live != shown || live.evidence(decision.quote) == null) {
                        if (live == null) throw Blocked("No visible result to confirm.")
                        screen = live
                        last = "No proof. Quote exact visible text or report blocked."
                        return@repeat
                    }
                    // Never repeat a model's unverified claim of success.
                    return if (acted) "$app · ${decision.quote}" else live.evidence(decision.quote)!!.take(220)
                }
                "blocked", "ask" -> throw Blocked(decision.reply.ifBlank { "The model couldn’t finish." })
                else -> throw Blocked("Unknown model tool.")
            }
        }
        throw Blocked("Too many steps. Stopped.")
    }

    private suspend fun back(run: Long, before: Screen): Screen {
        currentCoroutineContext().ensureActive()
        if (!gate.current(run) || service.inspect(before.packageId)?.screen != before || !service.back()) {
            throw Blocked("Can’t go back safely.")
        }
        return awaitScreen { service.inspect(before.packageId)?.screen?.takeIf { it != before } }
            ?: throw Blocked("Couldn’t verify Back.")
    }

    private suspend fun act(run: Long, step: Step, target: Target, before: Screen): Screen {
        val pkg = before.packageId
        val app = service.title(pkg)
        val action = when (step) {
            is Step.Type -> "Typing in $app"
            is Step.Scroll -> if (step.down) "Scrolling down" else "Scrolling up"
            is Step.Tap -> "Tap " + target.labels.joinToString(" · ").ifBlank { "unnamed control ${target.bounds}" }
            else -> throw Blocked("Unsupported action.")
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
        show(action.take(64))
        yield()
        val live = service.inspect(pkg)?.takeIf { it.screen == before }
            ?: throw Blocked("The app changed. Stopped.")
        if (!gate.dispatch(run, live.screen, target, needsGate) { service.act(live, target, step) }) {
            throw Blocked("Control changed or unavailable. Stopped.")
        }
        if (remember && kind != null) approvals.edit().putBoolean("$pkg/$kind", true).apply()
        show("Checking $app…")
        val updated = awaitScreen {
            service.inspect(pkg)?.screen?.takeIf {
                it.confirms(step, before, target) || (step is Step.Tap && it != before && it.labels.isNotEmpty())
            }
        } ?: throw Blocked("Couldn’t verify the change. Check $app.")
        if (BuildConfig.DEBUG) Log.i("FlickTiming", "changeMs=${SystemClock.elapsedRealtime() - started}")
        return updated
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
        if (BuildConfig.DEBUG) Log.i("FlickTiming", "approvalMs=${SystemClock.elapsedRealtime() - started}")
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
    }

    fun windowChanged(pkg: String) {
        val app = pinned ?: return
        if (pkg.isEmpty() || pkg == app || transientSurface(pkg)) return
        // A window event alone can be an input method, a transient dialog or a delayed
        // event from a previous app. Check the active application, not the event text.
        if (service.foreground() == pkg && service.title(pkg).isNotEmpty()) interrupt()
    }

    private fun transientSurface(pkg: String) = pkg == service.packageName || pkg == "com.android.systemui" ||
        pkg.contains("inputmethod", true) || pkg.contains("keyboard", true)

    fun interrupt() {
        if (busy) stop("Paused. Ask again when you’re ready.")
    }

    private fun voice() {
        interrupt()
        pill.dismiss()
        service.startActivity(Intent(service, TalkActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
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
        if (started != 0L && BuildConfig.DEBUG) Log.i("FlickTiming", "requestMs=${SystemClock.elapsedRealtime() - started}")
        started = 0L
        answer = null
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
