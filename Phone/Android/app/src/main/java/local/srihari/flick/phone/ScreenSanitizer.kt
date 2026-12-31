package local.srihari.flick.phone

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
    fun confirms(step: Step, previous: Screen, target: Target): Boolean {
        if (packageId != previous.packageId) return false
        val same = targets.singleOrNull { it.path == target.path && it.id == target.id }
        return when (step) {
            is Step.Type -> same?.labels?.contains(step.value) == true
            is Step.Scroll -> labels.isNotEmpty() && labels != previous.labels
            is Step.Tap -> same != null && same.labels == target.labels &&
                ((target.checked != null && same.checked == !target.checked) ||
                    (!target.selected && same.selected))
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
