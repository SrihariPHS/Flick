package local.srihari.flick.phone

import android.content.Intent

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
    // Bring the existing task forward. Only its visible page can tell us whether it is safe to go up.
    const val launchFlags = Intent.FLAG_ACTIVITY_NEW_TASK

    private val back = Regex("""(?i)(?:navigate up|(?:go )?back)(?: button)?""")
    fun goesBack(target: Target) = target.labels.any(back::matches) ||
        back.matches(resourceName(target))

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
            pay|buy|purchase|transfer|subscribe|unsubscribe|payment|format|bet|cash\s+out|deposit|forfeit|
            call|dial|install|allow|deny|grant|permit|sign\s*(?:in|out|up)|log\s*(?:in|out)|accounts?|permissions?|
            disable|turn\s+off|replace|overwrite|unpair|agree|accept|confirm|proceed|save
        )\b"""
    )
    private val ambiguous = Regex("(?i)^(?:yes|ok|okay|continue|next|go|done|apply|join|start now|try free)[.!?… ]*$")
    private val sort = Regex("""(?i)^order\s+by\b""")
    private val camelCase = Regex("""(?<=[a-z0-9])(?=[A-Z])""")
    private val formatting = Regex("""\p{Cf}""")
    private fun normalized(label: String) = java.text.Normalizer.normalize(label, java.text.Normalizer.Form.NFKC)
        .replace(formatting, "").replace('_', ' ').trim()

    private fun resourceName(target: Target) = target.id.substringAfterLast('/').replace(camelCase, " ").replace('_', ' ')

    private val unsaved = Regex("""(?i)\bsave\b|^(?:done|apply|ok|discard|cancel)$""")
    fun mayHaveWork(target: Target) = target.field && !target.empty || target.clickable &&
        (target.labels.any { unsaved.containsMatchIn(normalized(it)) } || unsaved.containsMatchIn(resourceName(target)))

    fun blocked(packageId: String, title: String) = packageId.isBlank() ||
        packageId == "android" || packageId.startsWith("local.srihari.flick.phone") ||
        sensitive.containsMatchIn("$packageId $title")

    fun protectedLabel(label: String) = systemPrompt.containsMatchIn(label)
    private val failure = Regex(
        """(?ix)\b(?:not(?!\s+disturb)|cannot|\w+n['’]t|unable|failed|failure|error|retry|try\s+again|
            unsent|undelivered|unsuccessful|cancelled|canceled|rejected|declined)\b"""
    )
    fun failed(label: String) = failure.containsMatchIn(normalized(label))

    fun consequence(label: String) = consequence.containsMatchIn(normalized(label).replaceFirst(sort, ""))

    fun needsApproval(step: Step, target: Target): Boolean {
        if (step !is Step.Tap) return false
        return target.labels.none { it.any(Char::isLetterOrDigit) } ||
            target.labels.any { consequence(it) || ambiguous.matches(normalized(it)) } ||
            consequence(resourceName(target))
    }

    /** A switch the person didn't call by its name is theirs to confirm. */
    fun needsApproval(words: String, target: Target, screen: Screen) =
        target.checked != null && target !in switchChanges(words, screen)

    private val period = Regex("""(?i)(\d)[\s\p{Z}]*([ap])\.?m\.?(?!\p{L})""")
    private val time = Regex("""\b([01]?\d|2[0-3]):([0-5]\d)\b""")
    private val morning = Regex("""\b(?:in the |this )?morning\b""")
    private val evening = Regex("""\b(?:(?:in the |this )?(?:evening|afternoon)|tonight)\b""")
    private val alarmFirst = Regex("""\balarm (?:at|for) (\d{1,2}:\d{2})\b""")
    private val part = Regex("""[\p{L}\p{N}:'’]+""")
    // Android calls the switch at the top of a page "Use Bluetooth".
    private val articles = setOf("the", "a", "my", "use")

    // Keep the dots in a.m. and p.m. from looking like the end of a command.
    private fun clockWords(words: String) = words.replace(period, "$1 $2m")

    private fun switchName(name: String): List<String> {
        var text = clockWords(name.lowercase())
        if (':' in text) {
            text = text.replace(alarmFirst, "$1 alarm").replace(morning, "am").replace(evening, "pm").replace(time) {
                val hour = it.groupValues[1].toInt()
                val suffix = when (hour) {
                    0 -> " am"
                    in 13..23 -> " pm"
                    else -> ""
                }
                "${if (hour % 12 == 0) 12 else hour % 12}:${it.groupValues[2]}$suffix"
            }
        }
        val parts = part.findAll(text).map { it.value }.filterNot { it in articles }.toList()
        if (':' !in text) return parts
        // "8:30 alarm tonight" and "8:30 PM alarm" name the same switch.
        val (periods, rest) = parts.partition { it == "am" || it == "pm" }
        return rest + periods
    }

    private val direction = Regex("""(?i)\b(?:on|off)\b""")
    private val clauses = Regex("""(?i)\b(?:but|and|then|also|after that)\b|[,;]|[.!?]\s+""")
    private val polite = Regex("""(?i)(?: please| for me| now)*[.!?]*$""")
    private val question = Regex("""(?i)^(?:how|what|why|when|where|which|who|is|are|does|do i|did|should|has|have)\b""")
    private val literal = Regex("""(?i)^(?:type|write|say)\b""")
    private val leave = Regex("""(?i)^(?:(?:don[’']?t|do not|never) (?:(?:touch|change) )?|(?:leave|keep) )""")

    /** Read the direction and the name together. A plain tap or a question gives neither. */
    private fun instruction(words: String): Pair<Boolean, String>? {
        val text = Commands.clean(words).replace(polite, "")
        val name = text.substringAfter(' ', "")
        return when (text.substringBefore(' ').lowercase()) {
            "enable", "activate" -> true to name
            "disable", "deactivate" -> false to name
            "turn", "switch", "put" -> {
                val change = direction.findAll(name).singleOrNull() ?: return null
                change.value.equals("on", true) to name.removeRange(change.range)
            }
            else -> null
        }
    }

    fun wants(words: String) = instruction(words)?.first

    /** Only an unspecified time of day can match either half of the day, and only if unique. */
    private fun matchSwitch(name: String, screen: Screen): Target? {
        val said = switchName(name)
        if (said.isEmpty()) return null
        val timed = ':' in name
        // "wifi" is Wi-Fi.
        fun same(shown: List<String>) = said.joinToString("") == shown.joinToString("")
        return screen.targets.singleOrNull { t ->
            if (t.checked == null) return@singleOrNull false
            val label = t.labels.firstOrNull() ?: return@singleOrNull false
            val shown = switchName(label)
            label.length > 2 && (same(shown) || timed && same(shown.filterNot { it == "am" || it == "pm" }))
        }?.takeIf { it.clickable }
    }

    fun namedSwitch(words: String, screen: Screen): Target? {
        val (_, name) = instruction(words) ?: return null
        return if (several(words)) null else matchSwitch(name, screen)
    }

    private fun switchClauses(words: String): List<String> {
        val request = Commands.clean(words)
        if (question.containsMatchIn(request)) return emptyList()
        return clockWords(request).split(clauses).map(Commands::clean).takeWhile { !literal.containsMatchIn(it) }
    }

    fun leavesSwitches(words: String) = switchClauses(words).none { wants(it) != null }

    /** Only touch a switch if its own clause asks for a change, with no conflicting instruction. */
    fun switchChanges(words: String, screen: Screen) = switches(words, screen).first

    /** Those, and the ones that may be meant by another name: "dark mode" for Dark theme. The person confirms these. */
    fun mayChange(words: String, screen: Screen) = switches(words, screen).let { it.first + it.second }

    private fun switches(words: String, screen: Screen): Pair<Set<Target>, Set<Target>> {
        if (screen.targets.none { it.checked != null }) return emptySet<Target>() to emptySet()
        val unknown = mutableListOf<Pair<Boolean?, String>>()
        val changes = mutableSetOf<Target>()
        val skip = mutableSetOf<Target>()
        val directions = mutableMapOf<Target, Boolean>()
        val ambiguous = mutableSetOf<Target>()
        for (clause in switchClauses(words)) {
            if (leave.containsMatchIn(clause)) {
                val rest = clause.replaceFirst(leave, "").lowercase().removeSuffix(" alone")
                val name = instruction(rest)?.second ?: rest
                matchSwitch(name, screen)?.let(skip::add) ?: unknown.add(null to name)
                continue
            }
            val (on, name) = instruction(clause) ?: continue
            val target = matchSwitch(name, screen)
            if (target == null) {
                unknown += on to name
                continue
            }
            if (directions[target]?.let { it != on } == true) ambiguous += target
            directions[target] = on
            if (target.checked == on) skip += target else changes += target
        }
        val (on, name) = unknown.singleOrNull() ?: (null to "")
        // An alarm is known by its time. "Wi-Fi calling" is not Wi-Fi.
        val guesses = if (on == null || ':' in name) emptySet() else screen.targets.filterTo(mutableSetOf()) { t ->
            t.checked == !on && t.clickable && t !in directions && t !in skip &&
                t.labels.firstOrNull()?.let { !switchName(name).containsAll(switchName(it)) } == true
        }
        // "Dark mode" shares a word with Dark theme, so nothing else is offered for it.
        val near = guesses.filterTo(mutableSetOf()) { t -> switchName(t.labels.first()).any(switchName(name)::contains) }
        return changes - skip - ambiguous to near.ifEmpty { guesses }
    }

    /** What to say when the time they named is here only in the other half of the day, or in both. */
    fun unclear(words: String, screen: Screen): String? {
        val name = instruction(words)?.second ?: return null
        if (':' !in name || several(words) || screen.targets.any { it.forward } || matchSwitch(name, screen) != null) return null
        fun time(label: String) = switchName(label).filterNot { it == "am" || it == "pm" }
        val near = screen.targets.filter { it.checked != null }.mapNotNull { it.labels.firstOrNull() }.filter { time(it) == time(name) }
        return when (near.size) {
            0 -> null
            1 -> "Only this one is here: ${near.single()}."
            else -> "Which one: ${near.joinToString(" or ")}?"
        }
    }

    /** What to say when a switch was all that was asked for, and it now stands that way. */
    fun finished(words: String, switch: Target, after: Screen): String? = after.state(switch)?.takeIf {
        !several(words) && after.targets.any { t -> t.path == switch.path && t.checked != switch.checked && t.checked == wants(words) }
    }

    /** More than one thing was asked for. */
    fun several(words: String) = Regex("""(?i)\b(?:then|and|after that|also)\b|[,;]\s*\w+\s|[.!?]\s+\w""").containsMatchIn(clockWords(Commands.clean(words)))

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
        if (!Regex("""(?i)^(show|view|go to|take me|navigate|switch to|bring up|find|display)\b""")
                .containsMatchIn(Commands.clean(words))) return null
        val candidates = screen.targets.filter { t ->
            t.clickable && t.checked == null && !t.selected && t.labels.any { label ->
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
        if (name !in setOf("send", "submit", "post", "publish")) return null
        val id = resourceName(target).lowercase().split(' ')
        return name.takeUnless { consequence(id.filterNot { it == name }.joinToString(" ")) }
    }

    fun choose(step: Step, targets: List<Target>): Target? = when (step) {
        // A direct tap or open names a control but gives no direction for a switch.
        is Step.Tap -> targets.singleOrNull { target ->
            target.clickable && target.checked == null && (target.labels.any { it.equals(step.label, true) } ||
                (target.labels.isEmpty() && step.label.equals("unnamed button", true)))
        }
        // The field with the cursor, or the only one there is.
        is Step.Type -> targets.filter { it.empty }.let { all -> all.singleOrNull { it.focused } ?: all.singleOrNull() }
        is Step.Scroll -> targets.singleOrNull { if (step.down) it.forward else it.backward }
        else -> null
    }
}
