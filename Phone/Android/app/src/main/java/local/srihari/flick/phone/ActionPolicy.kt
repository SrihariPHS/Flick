package local.srihari.flick.phone

sealed interface Step {
    data class Open(val name: String) : Step
    data class Tap(val label: String) : Step
    data class TapId(val key: String) : Step
    data class Type(val value: String) : Step
    data class TypeAt(val key: String, val value: String) : Step
    data class Scroll(val down: Boolean) : Step
    data object Back : Step
    data object Read : Step
}

object Commands {
    private val prefix = Regex("^(?:(?:hey |okay |ok )?flick[, ]+|(?:um|uh|please|could you|can you|would you)[, ]+)+", RegexOption.IGNORE_CASE)
    private val split = Regex("(?:,? +(?:and +)?then +|, +(?=(?:tap|click|scroll|type) ))", RegexOption.IGNORE_CASE)
    private val named = Regex("(open|launch|tap|click|press|type) +(.+)", RegexOption.IGNORE_CASE)

    fun clean(raw: String) = raw.trim().replaceFirst(prefix, "").trim()
    fun stop(raw: String) = clean(raw).trimEnd('.', '!').lowercase() in
        setOf("stop", "stop now", "stop please", "stop flick", "cancel")

    // A text payload is literal. Never interpret its contents as another step.
    fun parse(raw: String): List<Step>? {
        val input = clean(raw)
        if (input.length !in 1..600 || input.any(Char::isISOControl)) return null
        val steps = mutableListOf<Step>()
        var remaining = input
        while (steps.size < 6) {
            val next = if (remaining.startsWith("type ", true)) null else split.find(remaining)
            val part = remaining.take(next?.range?.first ?: remaining.length).trim()
            val step = when (part.lowercase().trimEnd('.', '?')) {
                "read screen", "read the screen", "what do you see" -> Step.Read
                "scroll down", "scroll up" -> Step.Scroll(part.contains("down", true))
                else -> {
                    val (_, verb, value) = named.matchEntire(part)?.groupValues ?: return null
                    val label = value.trimEnd('.', '?').trim()
                    if (label.isBlank()) return null
                    when (verb.lowercase()) {
                        "open", "launch" -> if (steps.isEmpty()) Step.Open(label) else Step.Tap(label)
                        "type" -> Step.Type(value)
                        else -> Step.Tap(label.replaceFirst(Regex("^on +", RegexOption.IGNORE_CASE), ""))
                    }
                }
            }
            steps += step
            if (next == null) return steps
            remaining = remaining.substring(next.range.last + 1).trim()
        }
        return null
    }
}

object ActionPolicy {
    private val sensitive = Regex(
        "bank|wallet|finance|payment|password|passkey|authenticator|bitwarden|keepass|lastpass|dashlane|1password|" +
            "credential|paypal|venmo|revolut|monzo|money|chase|westpac|commbank|nab\\b|\\banz\\b|keyguard|" +
            "permissioncontroller|packageinstaller|systemui|autofill|vault|security center|accessibility suite",
        RegexOption.IGNORE_CASE
    )
    private val systemPrompt = Regex(
        "allow .* to|app permissions|permission manager|accessibility|device admin|install unknown|special app access|" +
            "allow only|while using|don.t allow|unrestricted access|full control|password|passkey|fingerprint|unlock|pin code",
        RegexOption.IGNORE_CASE
    )
    private val consequence = Regex(
        "delete|erase|remove|uninstall|discard|send|submit|publish|post|reply|forward|pay|buy|purchase|transfer|" +
            "call|install|allow|deny|grant|revoke|sign ?in|sign ?out|log ?in|log ?out|account|permission|subscribe|confirm",
        RegexOption.IGNORE_CASE,
    )

    fun blocked(packageId: String, title: String) = packageId.isBlank() ||
        packageId == "android" || packageId.startsWith("local.srihari.flick.phone") ||
        sensitive.containsMatchIn("$packageId $title")

    fun protectedLabel(label: String) = systemPrompt.containsMatchIn(label)
    fun consequence(label: String) = consequence.containsMatchIn(label)
    fun needsApproval(step: Step, target: Target): Boolean = when (step) {
        is Step.Tap, is Step.TapId -> target.labels.isEmpty() || consequence(target.labels.joinToString(" "))
        is Step.Type, is Step.TypeAt -> false
        else -> false
    }

    @Deprecated("Use the target-aware overload")
    fun needsApproval(step: Step, model: Boolean) = model || step is Step.Tap || step is Step.Type

    fun choose(step: Step, targets: List<Target>): Target? = targets.singleOrNull { target ->
        when (step) {
            is Step.Tap -> target.clickable && (target.labels.any { it.equals(step.label, true) } ||
                (target.labels.isEmpty() && step.label.equals("unnamed button", true)))
            is Step.TapId -> target.key() == step.key && target.clickable
            is Step.Type -> target.focusedEmpty
            is Step.TypeAt -> target.key() == step.key && target.focusedEmpty
            is Step.Scroll -> if (step.down) target.forward else target.backward
            else -> false
        }
    }

    private fun Target.key() = "t${path.hashCode().toUInt().toString(36)}"
}
