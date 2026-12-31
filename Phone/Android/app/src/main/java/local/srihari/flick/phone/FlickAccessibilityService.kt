package local.srihari.flick.phone

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo as Node
import android.view.accessibility.AccessibilityWindowInfo
import androidx.core.content.getSystemService

data class Launch(val packageId: String, val title: String, val intent: Intent)

fun android.content.Context.launchers(): List<Launch> {
    val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
    return packageManager.queryIntentActivities(main, 0).mapNotNull {
        val title = it.loadLabel(packageManager).toString()
        val pkg = it.activityInfo.packageName
        if (ActionPolicy.blocked(pkg, title)) return@mapNotNull null
        Launch(pkg, title, Intent.makeMainActivity(android.content.ComponentName(pkg, it.activityInfo.name)))
    }.distinctBy { it.packageId }.sortedBy { it.title }
}

class FlickAccessibilityService : AccessibilityService() {
    companion object {
        var current: FlickAccessibilityService? = null
            private set
    }
    lateinit var task: TaskController
        private set
    private val names = mutableMapOf<String, String>()

    override fun onServiceConnected() {
        task = TaskController(this)
        current = this
    }

    override fun onInterrupt() { if (::task.isInitialized) task.stop() }
    override fun onUnbind(intent: Intent?): Boolean {
        disconnect()
        return super.onUnbind(intent)
    }
    override fun onDestroy() {
        disconnect()
        super.onDestroy()
    }
    private fun disconnect() {
        if (current === this) current = null
        if (::task.isInitialized) task.shutdown()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null || !::task.isInitialized || !task.busy) return
        when (event.eventType) {
            AccessibilityEvent.TYPE_TOUCH_INTERACTION_START -> task.interrupt()
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> if (event.packageName != packageName) {
                task.windowChanged(event.packageName?.toString().orEmpty())
            }
        }
    }

    fun title(id: String): String = names.getOrPut(id) {
        launchers().firstOrNull { it.packageId == id }?.title.orEmpty()
    }

    fun foreground(): String? {
        if (getSystemService<KeyguardManager>()?.isDeviceLocked != false) return null
        val window = windows.firstOrNull { it.isActive && it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
            ?: return null
        return window.root?.packageName?.toString()?.takeUnless { it == packageName }
    }

    data class Live(val screen: Screen, val nodes: Map<Target, Node>)

    /** No event text, screenshots, background windows or saved trees. Fail closed on a partial tree. */
    fun inspect(expected: String): Live? {
        if (foreground() != expected) return null
        val title = title(expected)
        if (title.isBlank() || ActionPolicy.blocked(expected, title)) return null
        val allowed = getSharedPreferences("control", MODE_PRIVATE).getBoolean(expected, false)
        if (expected != "com.android.settings" && !allowed) return null
        val root = rootInActiveWindow ?: return null
        if (root.packageName?.toString() != expected || !root.refresh()) return null
        val labels = mutableListOf<String>()
        val nodes = mutableMapOf<Target, Node>()
        var count = 0
        var blocked = false
        // Set when part of a row is not for Flick. The row is left out. The rest of the page stays readable.
        var hidden = false
        fun visit(node: Node, path: String, depth: Int, inRow: Boolean): List<String> {
            if (blocked || !node.isVisibleToUser) return emptyList()
            if (++count > 450 || depth > 28 || node.packageName?.toString() != expected ||
                ScreenSanitizer.password(node.isPassword, node.inputType) ||
                (Build.VERSION.SDK_INT >= 34 && node.isAccessibilityDataSensitive)) {
                blocked = true
                return emptyList()
            }
            val text = node.text?.toString().orEmpty()
            val own = listOfNotNull(text, node.contentDescription?.toString(), node.hintText?.toString())
                .filter { it.isNotBlank() }.distinct()
            val row = node.isClickable
            if (own.any(ActionPolicy::protectedLabel)) {
                if (inRow && !row) hidden = true else blocked = true
                return emptyList()
            }
            if (own.any { it.length > 500 }) {
                blocked = true
                return emptyList()
            }
            val kept = labels.size
            labels.addAll(own)
            val names = own.toMutableList()
            for (i in 0 until node.childCount) {
                val child = node.getChild(i)
                if (child == null) {
                    blocked = true
                    break
                }
                val childNames = visit(child, "$path/$i", depth + 1, if (row) ScreenSanitizer.leadsAway(expected, node.className) else inRow)
                if (!child.isClickable && !child.isEditable) names += childNames
                if (blocked) break
            }
            if (row && hidden) {
                hidden = false
                labels.subList(kept, labels.size).clear()
                nodes.keys.removeAll { it.path.startsWith("$path/") }
                return emptyList()
            }
            // A tab that is open can no longer be tapped, but it says where the person is.
            if (node.isEnabled && (node.isClickable || node.isEditable || node.isScrollable || node.isSelected)) {
                val rect = Rect().also { node.getBoundsInScreen(it) }
                val actions = node.actionList.map { it.id }
                val target = Target(path, node.viewIdResourceName.orEmpty(), rect.toShortString(), names.distinct(),
                    node.isClickable && Node.ACTION_CLICK in actions,
                    node.isEditable && (text.isEmpty() || node.isShowingHintText) && Node.ACTION_SET_TEXT in actions,
                    Node.ACTION_SCROLL_FORWARD in actions, Node.ACTION_SCROLL_BACKWARD in actions,
                    if (node.isCheckable) node.isChecked else null, node.isSelected, node.isEditable && node.isFocused, node.isEditable)
                if (!rect.isEmpty) nodes[target] = node
            }
            return names
        }
        visit(root, "root", 0, false)
        if (blocked || count == 0 || foreground() != expected) return null
        return Live(Screen(expected, root.windowId, labels, nodes.keys.toList()), nodes)
    }

    fun act(live: Live, target: Target, step: Step): Boolean {
        val node = live.nodes[target] ?: return false
        if (!node.refresh() || !node.isVisibleToUser || !node.isEnabled ||
            ScreenSanitizer.password(node.isPassword, node.inputType) ||
            (Build.VERSION.SDK_INT >= 34 && node.isAccessibilityDataSensitive) ||
            node.windowId != live.screen.window || foreground() != live.screen.packageId) return false
        if (step is Step.Type && (!node.isEditable ||
                (!node.isShowingHintText && !node.text.isNullOrEmpty()))) return false
        if (step is Step.Tap && (if (node.isCheckable) node.isChecked else null) != target.checked) return false
        return when (step) {
            is Step.Tap -> node.performAction(Node.ACTION_CLICK)
            is Step.Type -> node.performAction(Node.ACTION_SET_TEXT, Bundle().apply {
                putCharSequence(Node.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, step.value)
            })
            is Step.Scroll -> node.performAction(if (step.down) Node.ACTION_SCROLL_FORWARD else Node.ACTION_SCROLL_BACKWARD)
            else -> false
        }
    }

    fun back(): Boolean = performGlobalAction(GLOBAL_ACTION_BACK)
}
