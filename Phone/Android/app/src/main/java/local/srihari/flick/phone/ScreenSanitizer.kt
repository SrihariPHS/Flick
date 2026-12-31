package local.srihari.flick.phone

import org.json.JSONArray
import org.json.JSONObject

data class Target(
    val path: String,
    val id: String,
    val bounds: String,
    val labels: List<String>,
    val clickable: Boolean,
    val focusedEmpty: Boolean,
    val forward: Boolean,
    val backward: Boolean,
    val checked: Boolean?,
    val selected: Boolean,
)

data class Screen(
    val packageId: String,
    val window: Int,
    val labels: List<String>,
    val targets: List<Target>,
) {
    // A key is valid only against this observation. Never look it up in a later tree.
    private val offered get() = targets.filter { it.clickable || it.focusedEmpty || it.forward || it.backward }.take(64)

    fun resolve(action: ModelAction, goal: String = ""): Pair<Step, Target>? {
        val index = action.key.removePrefix("e").toIntOrNull() ?: return null
        if (action.key != "e$index") return null
        val t = offered.getOrNull(index - 1) ?: return null
        if (ActionPolicy.namedTarget(goal, this)?.let { it != t } == true) return null
        val step = when {
            action.kind == "tap" && t.clickable -> Step.Tap(t.labels.firstOrNull().orEmpty())
            action.kind == "type" && t.focusedEmpty && action.text.isNotBlank() &&
                action.text.length <= 600 && action.text.none(Char::isISOControl) -> Step.Type(action.text)
            action.kind == "scroll" && action.direction == "down" && t.forward -> Step.Scroll(true)
            action.kind == "scroll" && action.direction == "up" && t.backward -> Step.Scroll(false)
            else -> return null
        }
        return step to t
    }

    fun toolText(goal: String = ""): String {
        val named = ActionPolicy.namedTarget(goal, this)
        val controls = JSONObject()
        val covered = mutableSetOf<String>()
        offered.forEachIndexed { i, t ->
            if (named != null && t != named) return@forEachIndexed
            val actions = buildList {
                if (t.clickable) add("tap")
                if (t.focusedEmpty) add("type")
                if (t.forward) add("scroll down")
                if (t.backward) add("scroll up")
                if (t.selected) add("selected")
                if (t.checked != null) add(if (t.checked) "on" else "off")
            }
            val names = if (t.clickable || t.focusedEmpty) t.labels.take(4) else emptyList()
            covered.addAll(names)
            val key = "e${i + 1}"
            val name = names.joinToString(" / ").take(150).ifBlank { "(unnamed)" }
            controls.put(if (controls.has(name)) "$name ($key)" else name,
                JSONObject().put("key", key).put("action", actions.joinToString(" ")))
        }
        val other = labels.distinct().filterNot(covered::contains).take(40).map { it.take(160) }
        return JSONObject().put("controls", controls).put("text", JSONArray(other)).toString()
    }

    fun evidence(quote: String): String? = labels.firstOrNull {
        quote.length in 2..160 && it.contains(quote, true)
    }

    fun confirms(step: Step, previous: Screen, target: Target): Boolean {
        if (packageId != previous.packageId) return false
        val same = targets.singleOrNull { it.path == target.path && it.id == target.id }
        return when (step) {
            is Step.Type -> same?.labels?.contains(step.value) == true && !same.focusedEmpty && window == previous.window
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
