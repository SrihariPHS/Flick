package local.srihari.flick.phone

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.animation.OvershootInterpolator
import android.widget.*

internal fun Context.dp(n: Int) = (n * resources.displayMetrics.density).toInt()
internal fun Context.rounded(color: Int, radius: Int = 18) = GradientDrawable().apply {
    setColor(getColor(color))
    cornerRadius = dp(radius).toFloat()
}
internal fun Context.line(vertical: Boolean = false) = LinearLayout(this).apply {
    orientation = if (vertical) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
    gravity = Gravity.CENTER_VERTICAL
}
internal fun Context.label(value: String, small: Boolean = false) = TextView(this).apply {
    text = value
    textSize = if (small) 14f else 16f
    setTextColor(getColor(if (small) R.color.muted else R.color.ink))
    setPadding(dp(10), dp(6), dp(10), dp(6))
}
internal fun Context.icon(title: String, image: Int, color: Int = R.color.ink, perform: () -> Unit) =
    ImageButton(this).apply {
        contentDescription = title
        setImageResource(image)
        setColorFilter(getColor(color))
        background = RippleDrawable(android.content.res.ColorStateList.valueOf(0x33888888), null, rounded(R.color.well, 24))
        layoutParams = LinearLayout.LayoutParams(dp(48), dp(48))
        setOnClickListener { perform() }
    }
internal fun Context.button(title: String, primary: Boolean = false, action: () -> Unit) =
    Button(this).apply {
        text = title
        isAllCaps = false
        minHeight = dp(48)
        textSize = 15f
        setTextColor(getColor(if (primary) R.color.panel else R.color.ink))
        background = RippleDrawable(android.content.res.ColorStateList.valueOf(0x33888888),
            rounded(if (primary) R.color.ink else R.color.well), null)
        stateListAnimator = null
        setPadding(dp(12), dp(8), dp(12), dp(8))
        filterTouchesWhenObscured = true
        setOnClickListener { action() }
    }
internal fun Context.panel() = line(true).apply {
    setPadding(dp(8), dp(7), dp(8), dp(8))
    background = rounded(R.color.panel, 28)
    elevation = dp(10).toFloat()
}
internal fun View.rise() {
    if (!ValueAnimator.areAnimatorsEnabled()) return
    alpha = 0f
    translationY = context.dp(16).toFloat()
    animate().translationY(0f).alpha(1f).setDuration(240).setInterpolator(OvershootInterpolator(.65f)).start()
}
internal fun LinearLayout.flex(view: View) = addView(view, LinearLayout.LayoutParams(0, -2, 1f))

enum class Approval { DENY, ONCE, ALWAYS }

class WorkPill(private val service: FlickAccessibilityService, private val stop: () -> Unit, private val talk: () -> Unit, private val outside: () -> Unit) {
    private val wm = service.getSystemService(WindowManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var container: LinearLayout? = null

    fun render(status: String, prompt: String? = null, choose: ((Approval) -> Unit)? = null, remember: String? = null, finished: Boolean = false) = with(service) {
        val view = container ?: panel().also {
            val params = WindowManager.LayoutParams(
                (resources.displayMetrics.widthPixels - dp(24)).coerceAtMost(dp(410)), -2,
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                    (if (BuildConfig.DEBUG) 0 else WindowManager.LayoutParams.FLAG_SECURE),
                PixelFormat.TRANSLUCENT
            ).apply { gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL; y = dp(12) }
            // ACTION_OUTSIDE does not consume or record the person's touch in another app.
            it.setOnTouchListener { _, event ->
                // Accessibility sends a synthetic outside event with no tool or device.
                if (event.action == android.view.MotionEvent.ACTION_OUTSIDE &&
                    (event.deviceId != 0 || event.getToolType(0) != android.view.MotionEvent.TOOL_TYPE_UNKNOWN)) outside()
                false
            }
            wm.addView(it, params)
            it.rise()
            container = it
        }
        handler.removeCallbacksAndMessages(null)
        view.removeAllViews()
        view.addView(line().apply {
            addView(ImageView(context).apply {
                setImageResource(R.drawable.ic_mark)
                setColorFilter(getColor(R.color.signal))
            }, dp(30), dp(30))
            flex(label(status).apply {
                maxLines = if (finished) 6 else 2
                accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            })
            if (finished) addView(icon("Dismiss", R.drawable.ic_close) { dismiss() })
            else {
                addView(icon("Talk", R.drawable.ic_talk, perform = talk))
                addView(icon("Stop", R.drawable.ic_stop, R.color.danger, stop))
            }
        })
        if (prompt != null && choose != null) {
            val text = label(prompt)
            val scroll = ScrollView(service).apply { addView(text) }
            val limit = minOf(dp(132), resources.displayMetrics.heightPixels / 4)
            text.measure(View.MeasureSpec.makeMeasureSpec(
                minOf(resources.displayMetrics.widthPixels - dp(24), dp(410)) - dp(16), View.MeasureSpec.EXACTLY),
                View.MeasureSpec.UNSPECIFIED)
            view.addView(scroll, -1, minOf(text.measuredHeight, limit))
            val always = remember?.let { kind ->
                CheckBox(service).apply {
                    this.text = "Always allow “$kind” in this app"
                    setTextColor(getColor(R.color.ink))
                    filterTouchesWhenObscured = true
                    view.addView(this)
                }
            }
            view.addView(line().apply {
                flex(button("Deny") { choose(Approval.DENY) })
                addView(Space(context), dp(8), 1)
                flex(button("Allow", true) { choose(if (always?.isChecked == true) Approval.ALWAYS else Approval.ONCE) })
            })
        }
    }

    fun result(value: String) {
        runCatching { render(value, finished = true) }
        handler.postDelayed(::dismiss, if (value.length > 28) 6500L else 2300L)
    }
    fun dismiss() {
        handler.removeCallbacksAndMessages(null)
        container?.let { runCatching { wm.removeViewImmediate(it) } }
        container = null
    }
}
