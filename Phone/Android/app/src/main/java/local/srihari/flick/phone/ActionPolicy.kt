package local.srihari.flick.phone

sealed interface Step {
    data class Open(val name: String) : Step
    data class Tap(val label: String) : Step
    data class Type(val value: String) : Step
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
                "go back", "back" -> Step.Back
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
    // Keep in step with Windows/src/safety.rs. Also check Android resource names and
    // ambiguous confirmations. Only the person can opt in to remembering one kind.
    private val consequence = Regex(
        """(?ix)\b(?:
            delete|erase|remove|uninstall|discard|don[’']t\s+save|trash|bin|destroy|wipe|
            clear|reset|revert|deactivate|forget\s+this|shut\s+down|restart|revoke|merge|
            leave|exit\s+without|quit\s+without|cancel\s+(?:(?:my|your|this)\s+)?(?:order|subscription|booking|membership|plan)|
            send|submit|publish|post|reply|forward|tweet|share|upload|checkout|order|bid|book\s+now|
            pay|buy|purchase|transfer|subscribe|payment|format|bet|cash\s+out|deposit|forfeit|
            call|dial|install|allow|deny|grant|permit|sign\s*(?:in|out|up)|log\s*(?:in|out)|accounts?|permissions?|
            disable|turn\s+off|replace|overwrite|unpair|agree|accept|confirm|proceed|save\s+changes
        )\b"""
    )
    private val ambiguous = Regex("(?i)^(?:yes|ok|okay|continue|next|go|done|apply|save|join|start now|try free)[.!?… ]*$")
    private fun normalized(label: String) = java.text.Normalizer.normalize(label, java.text.Normalizer.Form.NFKC)
        .replace(Regex("""\p{Cf}"""), "").replace('_', ' ').trim()

    fun blocked(packageId: String, title: String) = packageId.isBlank() ||
        packageId == "android" || packageId.startsWith("local.srihari.flick.phone") ||
        sensitive.containsMatchIn("$packageId $title")

    fun protectedLabel(label: String) = systemPrompt.containsMatchIn(label)
    fun consequence(label: String) = consequence.containsMatchIn(normalized(label))

    fun needsApproval(step: Step, target: Target): Boolean {
        if (step !is Step.Tap) return false
        return target.labels.none { it.any(Char::isLetterOrDigit) } ||
            target.labels.any { consequence(it) || ambiguous.matches(normalized(it)) } ||
            consequence(target.id.substringAfterLast('/'))
    }

    /** Whether something is to be turned on (true) or off (false). Null when that isn't asked, or both are. */
    fun wants(words: String): Boolean? {
        val on = Regex("""(?i)\b(?:(?:turn|switch|put)\b[^.,;]*\bon|enable|activate)\b""").containsMatchIn(words)
        val off = Regex("""(?i)\b(?:(?:turn|switch|put)\b[^.,;]*\boff|disable|deactivate)\b""").containsMatchIn(words)
        return if (on == off) null else on
    }

    /**
     * The one switch a request is about, when it says nothing but on or off and that name. "Don't turn off Wi-Fi",
     * "how do I turn off Wi-Fi" and "turn off Wi-Fi calling" all hold more words, so they are for the model.
     */
    fun namedSwitch(words: String, screen: Screen): Target? {
        if (wants(words) == null || several(words)) return null
        fun parts(s: String) = Regex("""[\p{L}\p{N}:'’-]+""").findAll(s.lowercase()).map { it.value }.filterNot { it in setOf("am", "pm", "the", "a", "my") }.toList()
        val said = parts(Commands.clean(words).replace(Regex("""(?i)^(?:(?:can|could|would) you )?(?:please )?|(?: please| for me| now)*[.!?]*$"""), ""))
            .filterNot { it in setOf("turn", "switch", "put", "on", "off", "enable", "disable", "activate", "deactivate") }
        return screen.targets.filter { t ->
            t.checked != null && t.clickable && t.labels.firstOrNull().orEmpty().let { it.length > 2 && parts(it).isNotEmpty() && said == parts(it) }
        }.singleOrNull()
    }

    /** "Don't turn on Wi-Fi" and "is Wi-Fi on?" are no reason to switch anything, whatever a model makes of them. */
    fun leavesSwitches(words: String) = Regex("""(?i)\b(?:don[’']?t|do not(?! disturb)|never)\b[^.,;]*\b(?:on|off|turn|switch|enable|disable)\b|^(?:please )?(?:how|what|why|when|where|which|who|is|are|does|do i|did|should|has|have)\b""")
        .containsMatchIn(Commands.clean(words))

    /** More than one thing was asked for. */
    fun several(words: String) = Regex("""(?i)\b(?:then|and|after that|also)\b|[,;]\s*\w+\s|[.!?]\s+\w""").containsMatchIn(Commands.clean(words))

    /** The request without the app it is for. Clock has a tab called Clock. */
    fun within(words: String, app: String): String =
        if (app.isEmpty()) words else words.replace(Regex("""(?i)\s+(?:in|on|of) (?:the |my )?${Regex.escape(app)}(?: app)?(?!\w)"""), "")

    fun selectedDestination(words: String, app: String, screen: Screen): String? {
        val request = Commands.clean(words).trimEnd('?', '.', '!')
        return screen.targets.asSequence().filter { it.selected }.flatMap { it.labels }.firstOrNull { label ->
            val item = Regex.escape(label)
            val name = Regex.escape(app)
            Regex("""(?i)(?:show(?: me)?|view|go to|take me to|navigate to|switch to|bring up|find|display) (?:the )?${item}s?(?: tab)?(?: (?:in|on) $name)?""")
                .matches(request)
        }
    }

    // A small model may copy an example ID or confuse adjacent rows. For navigation,
    // refuse a different button when the person already named a unique visible label.
    fun namedTarget(words: String, screen: Screen): Target? {
        if (!Regex("""(?i)^(show|view|go to|take me|navigate|switch|bring up|find|display)\b""")
                .containsMatchIn(Commands.clean(words))) return null
        val candidates = screen.targets.filter { t ->
            t.clickable && !t.selected && t.labels.any { label ->
                label.length in 3..60 && !label.equals("app", true) &&
                    Regex("""(?i)(?<!\w)${Regex.escape(label)}s?(?!\w)""").containsMatchIn(words)
            }
        }
        return candidates.singleOrNull()
    }

    fun matchesNavigation(words: String, screen: Screen, target: Target): Boolean {
        if (target.labels.any { it.equals("Start", true) || it.equals("Pause", true) } &&
            target.labels.none { words.contains(it, true) }) return false
        return namedTarget(words, screen)?.let { it == target } ?: true
    }

    fun rememberKind(target: Target): String? {
        val name = target.labels.singleOrNull()?.lowercase() ?: return null
        if (consequence(target.id.substringAfterLast('/')) &&
            !target.id.substringAfterLast('/').lowercase().split('_').contains(name)) return null
        return name.takeIf { it in setOf("send", "submit", "post", "publish") }
    }

    fun choose(step: Step, targets: List<Target>): Target? = when (step) {
        is Step.Tap -> targets.singleOrNull { target ->
            target.clickable && (target.labels.any { it.equals(step.label, true) } ||
                (target.labels.isEmpty() && step.label.equals("unnamed button", true)))
        }
        // The field with the cursor, or the only one there is.
        is Step.Type -> targets.filter { it.empty }.let { all -> all.singleOrNull { it.focused } ?: all.singleOrNull() }
        is Step.Scroll -> targets.singleOrNull { if (step.down) it.forward else it.backward }
        else -> null
    }
}
