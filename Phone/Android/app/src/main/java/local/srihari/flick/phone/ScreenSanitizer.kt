package local.srihari.flick.phone

import org.json.JSONArray
import org.json.JSONObject

data class Target(
    val path: String,
    val id: String,
    val bounds: String,
    val labels: List<String>,
    val clickable: Boolean,
    /** A text field with nothing in it. What is already written is never replaced. */
    val empty: Boolean,
    val forward: Boolean,
    val backward: Boolean,
    val checked: Boolean?,
    val selected: Boolean,
    val focused: Boolean = false,
    val field: Boolean = false,
)

data class Screen(
    val packageId: String,
    val window: Int,
    val labels: List<String>,
    val targets: List<Target>,
) {
    // A key is valid only against this observation. Never look it up in a later tree.
    private val offered get() = targets.filter { it.clickable || it.empty || it.forward || it.backward }.take(64)

    fun canTap(t: Target, goal: String) = canTap(t, if (t.checked == null) emptySet() else ActionPolicy.mayChange(goal, this))

    private fun canTap(t: Target, changes: Set<Target>) = t.clickable && !t.field &&
        (t.checked == null || t in changes) && (!ActionPolicy.goesBack(t) || leavable())

    fun resolve(action: ModelAction, goal: String = ""): Pair<Step, Target?>? {
        if (action.kind == "back") return if (leavable()) Step.Back to null else null
        val index = action.key.removePrefix("e").toIntOrNull() ?: return null
        if (action.key != "e$index") return null
        val t = offered.getOrNull(index - 1) ?: return null
        if (ActionPolicy.namedTarget(goal, this)?.let { it != t } == true) return null
        val step = when {
            action.kind == "tap" && canTap(t, goal) -> Step.Tap(t.labels.firstOrNull().orEmpty())
            action.kind == "type" && t.empty && action.text.isNotBlank() &&
                action.text.length <= 600 && action.text.none(Char::isISOControl) -> Step.Type(action.text)
            action.kind == "scroll" && action.direction == "down" && t.forward -> Step.Scroll(true)
            action.kind == "scroll" && action.direction == "up" && t.backward -> Step.Scroll(false)
            else -> return null
        }
        return step to t
    }

    fun toolText(goal: String = ""): String {
        val named = ActionPolicy.namedTarget(goal, this)
        val changes = ActionPolicy.mayChange(goal, this)
        val controls = JSONObject()
        val covered = mutableSetOf<String>()
        offered.forEachIndexed { i, t ->
            if (named != null && t != named) return@forEachIndexed
            val actions = buildList {
                // A field only waits for words, so a tap on it would be a wasted step.
                if (t.empty) add("type") else if (canTap(t, changes)) add("tap")
                if (t.forward) add("scroll down")
                if (t.backward) add("scroll up")
            }
            val names = if (t.clickable || t.empty) t.labels.take(4) else emptyList()
            covered.addAll(names)
            val key = "e${i + 1}"
            val name = names.joinToString(" / ").take(150).ifBlank { if (t.forward) "(more below)" else if (t.backward) "(more above)" else "(unnamed)" }
            controls.put(if (controls.has(name)) "$name ($key)" else name,
                JSONObject().put("key", key).put("action", actions.joinToString(", ")).apply {
                    if (t.checked != null) put("is", "switch, " + if (t.checked) "on" else "off") else if (t.selected) put("is", "open")
                    else if (t.field && !t.empty) put("is", "filled in")
                })
        }
        val other = labels.distinct().filterNot(covered::contains).take(40).map { it.take(160) }
        return JSONObject().put("controls", controls).put("text", JSONArray(other)).toString()
    }

    /** Below the app's first page, with nothing half done that going back could lose. */
    fun leavable() = targets.any { it.clickable && "Navigate up" in it.labels } && targets.none(ActionPolicy::mayHaveWork)

    /** How a switch stands after a tap, in words. */
    fun state(target: Target): String? = targets.singleOrNull { it.path == target.path && it.id == target.id }
        ?.takeIf { it.checked != null && it.labels == target.labels }
        ?.let { "${it.labels.firstOrNull().orEmpty()} is now ${if (it.checked == true) "on" else "off"}" }

    /** Why a choice was turned down, in words a model can act on. */
    fun offers(key: String, goal: String = ""): String = offered.getOrNull((key.removePrefix("e").toIntOrNull() ?: 0) - 1)?.let {
        if (it.empty) "$key only takes type. Send {\"tool\":\"act\",\"actions\":[{\"kind\":\"type\",\"key\":\"$key\",\"text\":\"the words for this field\"}]}" else if (it.field) "$key is filled in already"
        else if (!it.clickable) "$key only scrolls. Send {\"tool\":\"act\",\"actions\":[{\"kind\":\"scroll\",\"key\":\"$key\",\"direction\":\"${if (it.forward) "down" else "up"}\"}]}"
        else if (it.checked != null && ActionPolicy.leavesSwitches(goal)) "$key is a switch. Use the row to open the page."
        else if (it.checked != null) "${state(it)}. Leave it as shown. If the choice is unclear, ask."
        else "$key does not do that"
    } ?: "There is no $key"

    /** A short quote like "sent" must not hide "Message not sent" in the same label. */
    fun failedEvidence(quote: String) = quote.length in 3..160 &&
        labels.any { it.contains(quote, true) && ActionPolicy.failed(it) }

    /** What on this screen backs the words: text that is there, or how a switch stands. */
    fun evidence(quote: String): String? {
        if (quote.length !in 3..160) return null
        return labels.firstOrNull { it.contains(quote, true) && !ActionPolicy.failed(it) }
            ?: targets.mapNotNull(::state).firstOrNull { quote.contains(it, true) }
    }

    fun confirms(step: Step, previous: Screen, target: Target): Boolean {
        if (packageId != previous.packageId) return false
        val same = targets.singleOrNull { it.path == target.path && it.id == target.id }
        return when (step) {
            is Step.Type -> same?.labels?.contains(step.value) == true && !same.empty && window == previous.window
            is Step.Scroll -> labels.isNotEmpty() && labels != previous.labels
            is Step.Tap -> same != null && same.labels == target.labels &&
                ((target.checked != null && same.checked == !target.checked) ||
                    (!target.selected && same.selected))
            is Step.Back -> window != previous.window || labels != previous.labels
            else -> false
        }
    }
}

object ScreenSanitizer {
    /**
     * "Passwords and accounts" as a row of Android's own Settings only leads somewhere, so that row can be left out and
     * the list still be read. Anywhere else, and on any button, such words mean the page itself is private: it may show
     * the secret right beside them.
     */
    fun leadsAway(packageId: String, className: CharSequence?): Boolean =
        packageId == "com.android.settings" && className?.endsWith("Layout") == true

    // Inspect metadata before asking the framework for text, hints or descriptions.
    fun password(flag: Boolean, inputType: Int): Boolean {
        val variation = inputType and 0xff0
        return flag || when (inputType and 0xf) {
            1 -> variation in setOf(0x80, 0x90, 0xe0) // password, visible password, web password
            2 -> variation == 0x10 // numeric PIN
            else -> false
        }
    }
}
