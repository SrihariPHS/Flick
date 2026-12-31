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
    /** Time spent waiting for the person, which is never held against a task. */
    private var waited = 0L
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
        waited = 0
        job = scope.launch(start = CoroutineStart.LAZY) {
            val result = try {
                execute(run, words)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Blocked) {
                e.message!!
            } catch (_: java.net.SocketTimeoutException) {
                "The model took too long to reply."
            } catch (e: Refused) {
                e.message!!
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
        service.startActivity(app.intent.addFlags(ActionPolicy.launchFlags))
        suspend fun came() = awaitScreen { service.foreground()?.takeIf { it == app.packageId } } != null
        if (!came()) {
            // It can come back with another app's page on top, which Flick may not read. What is on it is theirs to give up.
            val home = service.packageManager.resolveActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), 0)
            val over = service.foreground()?.takeIf { it != home?.activityInfo?.packageName }
                ?: throw Blocked("Couldn’t confirm the app opened.")
            ask("${app.title} is still on a page of ${service.title(over).ifBlank { "another app" }}.\nStart ${app.title} again? Anything unsaved there is lost.")
            service.startActivity(app.intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK))
            if (!came()) throw Blocked("Couldn’t confirm the app opened.")
        }
        pinned = app.packageId
        return app
    }

    private suspend fun read(pkg: String): Screen = awaitScreen {
        service.inspect(pkg)?.screen?.takeIf { it.labels.isNotEmpty() || it.targets.isNotEmpty() }
    } ?: throw Blocked("Can’t read this screen. Check app access in Flick settings.")

    /** An app comes back on the page it was left on. Go up from there, unless something is half written on it. */
    private suspend fun firstPage(opened: Screen): Screen {
        var page = stable(opened)
        repeat(3) {
            if (!page.leavable() || service.inspect(page.packageId)?.screen != page || !service.back()) return page
            page = awaitScreen { service.inspect(page.packageId)?.screen?.takeIf { it != page } }?.let { stable(it) } ?: return page
        }
        return page
    }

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
                val app = open(step.name)
                if (app.packageId == "com.android.settings") {
                    firstPage(read(app.packageId))
                }
                result = "Opened ${app.title}"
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
            val before = find(run, step, pkg)
            if (before == null) {
                // An app comes back where it was left, which may be the very place asked for.
                val page = read(pkg)
                if (step !is Step.Tap || page.labels.none { it.equals(step.label, true) }) {
                    if (page.targets.any(ActionPolicy::mayHaveWork)) throw Blocked("This page isn’t finished. Save or leave it, then ask again.")
                    throw Blocked(if (step is Step.Tap) "No “${step.label.take(40)}” here. Check the name, or app access in Flick settings." else "Check app access in Flick settings.")
                }
                result = "${step.label} is already open"
                continue
            }
            val target = ActionPolicy.choose(step, before.targets) ?: throw Blocked("No unique control.")
            val after = act(run, step, target, before)
            result = when {
                after == before -> "Nothing changed. Check ${service.title(pkg)}."
                step is Step.Tap && after.labels.any { it.equals(step.label, true) } && ActionPolicy.choose(step, after.targets) == null -> "Opened ${step.label}"
                step is Step.Tap && !after.confirms(step, before, target) -> "Tapped ${step.label}"
                !after.confirms(step, before, target) -> "Screen changed. Check ${service.title(pkg)}."
                step is Step.Type -> "Text entered"
                step is Step.Scroll -> "Visible content changed"
                else -> "Selection changed"
            }
        }
        return result
    }

    /** The screen that offers what a step names, further down the list if need be. */
    private suspend fun find(run: Long, step: Step, pkg: String): Screen? {
        fun offers(screen: Screen): Boolean {
            if (ActionPolicy.choose(step, screen.targets) != null) return true
            if (step is Step.Tap && screen.targets.any { t -> t.checked != null && t.labels.any { it.equals(step.label, true) } }) {
                throw Blocked("That’s a switch. Say whether to turn it on or off.")
            }
            return false
        }
        awaitScreen { service.inspect(pkg)?.screen?.takeIf(::offers) }?.let { return stable(it).takeIf(::offers) ?: it }
        if (step !is Step.Tap) return null
        repeat(8) {
            val here = read(pkg)
            if (offers(here)) return here
            if (here.labels.any { it.equals(step.label, true) }) return null
            val list = here.targets.singleOrNull { it.forward } ?: return null
            try {
                act(run, Step.Scroll(true), list, here)
            } catch (_: Blocked) {
                return null
            }
        }
        return null
    }

    private suspend fun executeModel(run: Long, words: String, config: ProviderConfig, key: String): String {
        // Never send the previous app to a model just because it was under the composer.
        // Ask the model for open/read first, unless the request names a single app.
        val mentioned = service.launchers().filter { app ->
            Regex("(?i)(?<!\\w)${Regex.escape(app.title)}(?!\\w)").containsMatchIn(words)
        }
        var screen: Screen? = null
        var last = "Choose open for a named app, read for the current app."
        // A page the person is looking at is where they want to be.
        var theirs: String? = null
        val named = mentioned.singleOrNull()
        if (named != null) {
            val current = awaitScreen { service.foreground() }
            // Keep the page in front when it is already readable.
            val shows = current == named.packageId && service.inspect(named.packageId) != null
            if (shows) theirs = named.packageId else open(named.title)
            pinned = named.packageId
            screen = read(named.packageId).let { if (shows) it else firstPage(it) }
            last = "${named.title} is open and shown. Use act on its controls."
        }
        val tried = mutableMapOf<Pair<Any?, ModelDecision>, Int>()
        var acted = false
        val soFar = mutableListOf<String>()
        // A switch is tapped once in a task. A second tap would only undo the first.
        val switched = mutableSetOf<Pair<String, List<String>>>()
        var left = 0
        val protectedTaps = mutableSetOf<Pair<String, Target>>()
        var unreadable = 0
        var whole = false
        repeat(40) {
            currentCoroutineContext().ensureActive()
            // Every other wait in here ends by itself, so a look between steps is enough.
            if (SystemClock.elapsedRealtime() - started - waited > 600_000) throw Blocked("Ten minutes is up. Nothing else will run.")
            // The first tree may still contain the outgoing activity during a transition.
            val shown = screen?.let { stable(it) }
            val app = shown?.let { service.title(it.packageId) }.orEmpty()
            val goal = ActionPolicy.within(words, app)
            if (shown != null) {
                val destination = ActionPolicy.selectedDestination(words, app, shown)
                if (destination != null && service.inspect(shown.packageId)?.screen == shown) return "$app · $destination"
                // Nothing to think about: one switch has that name.
                val switch = ActionPolicy.namedSwitch(goal, shown)
                if (switch != null && switched.isEmpty()) {
                    if (switch.checked == ActionPolicy.wants(goal)) return "$app · ${shown.state(switch)?.replace(" is now ", " is already ")}"
                    val after = act(run, Step.Tap(switch.labels.first()), switch, shown, goal)
                    ActionPolicy.finished(goal, switch, after)?.let { return "$app · $it" }
                    // Something came up instead, such as a question. That takes a model.
                    switched += switch.path to switch.labels
                    acted = true
                    last = "Tapped ${switch.labels.first()}. See whether anything is left to do."
                    soFar += "$app: Tapped ${switch.labels.first()}"
                    screen = after
                    return@repeat
                }
            }
            if (shown != null && !acted) ActionPolicy.unclear(goal, shown)?.let { throw Blocked(it) }
            show(if (app.isEmpty()) "Thinking…" else "Looking at $app…")
            val decision = try {
                withContext(Dispatchers.IO) {
                    Planner.decide(config, key, words, app, shown, last, soFar.takeLast(8)) {
                        scope.launch { if (gate.current(run) && busy && answer == null) show("Reading reply…") }
                    }
                }
            } catch (e: Unreadable) {
                // Small models slip on the format. Nothing was done, so one more go is safe.
                if (++unreadable > 1) throw Blocked("The model’s reply made no sense. Try another model.")
                last = "Your last reply was not one valid JSON tool. Output only the JSON object."
                return@repeat
            }
            unreadable = 0
            if (BuildConfig.DEBUG) Log.i("FlickTiming", "modelTool=${decision.tool}")
            // The same choice on the same screen leads nowhere new, also when there are others in between.
            // A clock on the screen ticks on, so no progress since counts as the same screen too.
            val again = maxOf(tried.merge(shown to decision, 1, Int::plus)!!, tried.merge(soFar.size to decision, 1, Int::plus)!!)
            if (again > 2) throw Blocked("The model went in circles. Stopped.")
            when (decision.tool) {
                "open" -> {
                    val launch = service.launchers().singleOrNull { it.title.equals(decision.app, true) }
                        ?: throw Blocked("No matching app.")
                    if (launch.packageId == shown?.packageId) {
                        val first = if (theirs == shown.packageId) shown else firstPage(shown)
                        last = if (first == shown) "$app is open already, on the page you see. Use act with one of the keys."
                            else "This is the first page of $app. Use its controls."
                        screen = first
                        return@repeat
                    } else {
                        if (mentioned.none { it.packageId == launch.packageId }) ask("Open ${launch.title} and share its screen text?")
                        open(launch.title)
                    }
                    screen = firstPage(read(launch.packageId))
                    last = "Opened ${launch.title}. Use its controls."
                }
                "read" -> {
                    val pkg = pinned ?: awaitScreen { service.foreground() } ?: throw Blocked("No app in front.")
                    pinned = pkg
                    screen = read(pkg)
                    last = if (shown == null) "This is the screen." else "Nothing new to read. What you look for may be further down: scroll. Or it is behind one of the controls: tap."
                }
                "act" -> {
                    if (shown == null) {
                        last = "Read the screen first."
                        return@repeat
                    }
                    // Validate the whole batch against the issued IDs. Discard its tail
                    // once the view changes, even if an ID happens to exist again.
                    val steps = decision.actions.map { action ->
                        shown.resolve(action, goal) ?: run {
                            if (action.kind == "back") throw Blocked("Can’t go back safely.")
                            last = "Nothing was done. ${shown.offers(action.key, goal)}. Use a listed key and one of its actions."
                            return@repeat
                        }
                    }
                    // What was chosen has to be there still. The rest of the screen may have moved on, as a clock does.
                    val live = service.inspect(shown.packageId)?.screen
                    val chosen = steps.first().second
                    if (live != shown && (live == null || live.window != shown.window || chosen == null || chosen !in live.targets)) {
                        screen = read(shown.packageId)
                        last = "View changed. Choose from the latest controls only."
                        return@repeat
                    }
                    for ((step, target) in steps) {
                        if (target != null && step is Step.Tap && !ActionPolicy.matchesNavigation(goal, shown, target)) {
                            last = "Different button. Choose the requested label from the new screen."
                            return@repeat
                        }
                        val now = target?.let(shown::state)
                        if (step is Step.Tap && now != null && !switched.add(target.path to target.labels)) {
                            if (left++ > 0) {
                                // With more than one thing asked, this one alone is not the end of it.
                                if (ActionPolicy.several(words)) throw Blocked("$now. The rest was not finished.")
                                return "$app · $now"
                            }
                            last = if (ActionPolicy.several(words)) "$now. That part is done, so leave it. Do the next part of the request with another control."
                                else "$now. You already switched it, so it was left alone. If that is all that was asked, use done with the quote: $now"
                            return@repeat
                        }
                        if (target != null && ActionPolicy.needsApproval(step, target) &&
                            !protectedTaps.add(shown.packageId to target)) throw Blocked("Already tried that action. Check $app.")
                        if (step is Step.Type && !words.contains(step.value, true)) ask("Type “${step.value}” in $app?")
                        val after = if (target == null) back(run, shown) else act(run, step, target, shown, goal)
                        acted = true
                        target?.let { ActionPolicy.finished(goal, it, after) }?.let { return "$app · $it" }
                        last = when (step) {
                            is Step.Tap -> "Tapped ${step.label.take(90)}" + target?.let(after::state)?.let { ". $it" }.orEmpty()
                            is Step.Type -> "Typed ${step.value.take(60)} into ${target?.labels?.firstOrNull().orEmpty()}"
                            is Step.Scroll -> "Scrolled"
                            else -> "Went back"
                        }
                        soFar += "$app: $last"
                        last += if (after == shown) ". Nothing changed, so try another control" else ". New text: " + after.labels.filterNot(shown.labels::contains).joinToString(" · ").take(140)
                        screen = after
                        if (after != shown) break
                    }
                }
                "done" -> {
                    val live = shown?.let { awaitScreen { service.inspect(it.packageId)?.screen } }
                        ?: throw Blocked("No visible result to confirm.")
                    val proof = live.evidence(decision.quote)
                    if (proof == null) {
                        if (live.failedEvidence(decision.quote)) throw Blocked("Couldn’t confirm that. Check $app.")
                        screen = live
                        last = "Those words are not on the screen. Send done again with a short quote that is there, such as a name or a heading."
                        return@repeat
                    }
                    // One quote proves one thing. With more than one asked, it has to look back over them all first.
                    if (acted && !whole && ActionPolicy.several(words)) {
                        whole = true
                        screen = live
                        last = "More than one thing may have been asked. Compare the request with done_so_far. Do what is left now. If nothing is left, send done again."
                        return@repeat
                    }
                    // Never repeat a model's unverified claim of success.
                    return if (!acted) proof.take(220) else "$app · ${proof.take(220)}"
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

    private suspend fun act(run: Long, step: Step, target: Target, before: Screen, goal: String? = null): Screen {
        val pkg = before.packageId
        val app = service.title(pkg)
        val action = when (step) {
            is Step.Type -> "Typing in $app"
            is Step.Scroll -> if (step.down) "Scrolling down" else "Scrolling up"
            is Step.Tap -> (when (target.checked) { true -> "Turn off "; false -> "Turn on "; null -> "Tap " }) + target.labels.joinToString(" · ").ifBlank { "unnamed control ${target.bounds}" }
            else -> throw Blocked("Unsupported action.")
        }
        val approvals = service.getSharedPreferences("approvals", 0)
        val kind = ActionPolicy.rememberKind(target)
        val needsGate = goal != null && ActionPolicy.needsApproval(goal, target, before) || ActionPolicy.needsApproval(step, target) &&
            (kind == null || !approvals.getBoolean("$pkg/$kind", false))
        var remember = false
        if (needsGate) {
            remember = ask("$app\n$action?", kind) == Approval.ALWAYS
            gate.approve(run, before, target)
        }
        show(action.take(64))
        yield()
        // What the person agreed to has to be exactly what is there. For anything else a clock may tick on.
        val live = service.inspect(pkg)?.takeIf {
            it.screen == before || (!needsGate && it.screen.window == before.window && target in it.screen.targets)
        }
            ?: throw Blocked("The app changed. Stopped.")
        if (step is Step.Tap && goal != null && !live.screen.canTap(target, goal)) {
            throw Blocked("Can’t tap that safely.")
        }
        if (!gate.dispatch(run, live.screen, target, needsGate) { service.act(live, target, step) }) {
            throw Blocked("Control changed or unavailable. Stopped.")
        }
        if (remember && kind != null) approvals.edit().putBoolean("$pkg/$kind", true).apply()
        show("Checking $app…")
        val updated = awaitScreen {
            service.inspect(pkg)?.screen?.takeIf {
                it.confirms(step, before, target) || (step is Step.Tap && it != before && it.labels.isNotEmpty())
            }
            // A plain tap that did nothing is worth knowing, not worth stopping for.
        } ?: service.inspect(pkg)?.screen?.takeIf { step is Step.Tap && !needsGate && it == before }
            ?: throw Blocked("Couldn’t verify the change. Check $app.")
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
        val since = SystemClock.elapsedRealtime()
        val selected = choice.await()
        waited += SystemClock.elapsedRealtime() - since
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
