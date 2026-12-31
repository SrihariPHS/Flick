package local.srihari.flick.phone

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.service.quicksettings.TileService
import android.speech.*
import android.text.InputType
import android.util.Log
import android.view.*
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.*
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

// Only the private voice entry point can start the microphone without pressing Talk here.
class TalkActivity : MainActivity()

open class MainActivity : ComponentActivity() {
    private lateinit var frame: FrameLayout
    private lateinit var request: EditText
    private lateinit var status: TextView
    private lateinit var mic: ImageButton
    private val task get() = FlickAccessibilityService.current?.task
    private val store by lazy { ProviderConfigStore(this) }
    private var inSettings = false
    private var recognizer: SpeechRecognizer? = null
    private var audioRequested = false
    private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (!audioRequested) return@registerForActivityResult
        audioRequested = false
        if (it) listen() else status.text = "Microphone off. You can type."
    }
    private val notifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (inSettings) settings()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        val created = SystemClock.uptimeMillis()
        super.onCreate(savedInstanceState)
        if (!BuildConfig.DEBUG) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        frame = FrameLayout(this).apply {
            setBackgroundColor(0x54000000)
            setOnClickListener { close() }
        }
        ViewCompat.setOnApplyWindowInsetsListener(frame) { view, insets ->
            val bounds = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(bounds.left + dp(12), bounds.top + dp(12), bounds.right + dp(12), bounds.bottom + dp(14))
            insets
        }
        setContentView(frame)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() { close() }
        })
        composer(savedInstanceState?.getString("draft").orEmpty())
        if (savedInstanceState?.getBoolean("settings") == true) settings()
        else if (this is TalkActivity && savedInstanceState == null) frame.post { listen() }
        frame.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                frame.viewTreeObserver.removeOnPreDrawListener(this)
                if (BuildConfig.DEBUG) Log.i("FlickTiming", "activityMs=${SystemClock.uptimeMillis() - created}")
                return true
            }
        })
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (this is TalkActivity) {
            composer(request.text.toString())
            frame.post { listen() }
        }
    }
    override fun onSaveInstanceState(outState: Bundle) {
        outState.putString("draft", request.text.toString())
        outState.putBoolean("settings", inSettings)
        super.onSaveInstanceState(outState)
    }
    override fun onResume() {
        super.onResume()
        if (inSettings) settings()
        else if (recognizer == null && !audioRequested) {
            task?.interrupt()
            status.text = task?.takeResult() ?: ready()
        }
    }
    override fun onStop() {
        cancelSpeech()
        super.onStop()
    }
    private fun close() {
        cancelSpeech()
        if (inSettings) composer(request.text.toString()) else finish()
    }

    private fun ready() = if (task == null) "Flick" else "Ready"
    private fun display(content: LinearLayout) {
        frame.removeAllViews()
        content.isClickable = true
        val width = minOf(dp(430), resources.displayMetrics.widthPixels - dp(24))
        frame.addView(ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(content)
            background = rounded(R.color.panel, 28)
            clipToOutline = true
        }, FrameLayout.LayoutParams(width, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL))
        content.rise()
    }

    private fun field(hintText: String, value: String = "", secret: Boolean = false) = EditText(this).apply {
        setSingleLine()
        hint = hintText
        if (secret) inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        setText(value)
        textSize = 16f
        minHeight = dp(48)
        setPadding(dp(14), dp(7), dp(10), dp(7))
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        setTextColor(getColor(R.color.ink))
        setHintTextColor(getColor(R.color.muted))
        background = rounded(R.color.well, 22)
    }

    private fun composer(draft: String) {
        inSettings = false
        status = label(ready()).apply { maxLines = 3 }
        request = field("Ask Flick", draft).apply {
            setSelection(length())
            imeOptions = imeOptions or EditorInfo.IME_ACTION_GO
            setOnEditorActionListener { _, action, event ->
                val submit = action == EditorInfo.IME_ACTION_GO ||
                    (event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN)
                if (submit) runWords(text.toString())
                submit
            }
        }
        mic = icon("Talk", R.drawable.ic_talk) {
            if (recognizer == null) listen() else {
                cancelSpeech()
                status.text = "Stopped"
            }
        }
        display(panel().apply {
            addView(line().apply {
                addView(ImageView(context).apply { setImageResource(R.drawable.flick) }, dp(38), dp(38))
                flex(status)
                addView(icon("Settings", R.drawable.ic_more) { settings() })
                addView(icon("Close", R.drawable.ic_close) { close() })
            })
            addView(line().apply {
                flex(request)
                addView(mic)
                addView(icon("Run", R.drawable.ic_run, R.color.signal) { runWords(request.text.toString()) })
            })
            if (task == null) addView(button("Set up phone control") { settings() }, -1, -2)
        })
        request.requestFocus()
        request.post {
            if (!inSettings && this !is TalkActivity) getSystemService(InputMethodManager::class.java)
                .showSoftInput(request, InputMethodManager.SHOW_IMPLICIT)
        }
    }

    private fun runWords(raw: String) {
        cancelSpeech()
        val words = raw.trim()
        if (words.isEmpty() || words.length > 600) {
            status.text = "Use 1–600 characters"
            return
        }
        if (Commands.stop(words)) {
            task?.stop()
            status.text = "Stopped"
            request.setText("")
            return
        }
        val control = task
        if (control == null) {
            val open = Commands.parse(words)?.singleOrNull() as? Step.Open
            val app = open?.let { launchers().singleOrNull { app -> app.title.equals(it.name, true) } }
            if (app == null) {
                status.text = "Enable phone control for this."
                return
            }
            runCatching { startActivity(app.intent) }.onFailure { status.text = "App unavailable"; return }
        } else {
            control.start(words)
        }
        finish()
    }

    private fun cancelSpeech() {
        audioRequested = false
        val old = recognizer
        recognizer = null
        old?.cancel()
        old?.destroy()
        mic.contentDescription = "Talk"
        mic.setImageResource(R.drawable.ic_talk)
    }

    private fun listen() {
        if (isFinishing || inSettings || isDestroyed) return
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            audioRequested = true
            permission.launch(Manifest.permission.RECORD_AUDIO)
            return
        }
        cancelSpeech()
        val local = Build.VERSION.SDK_INT >= 31 && SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
        val system = getSharedPreferences("control", MODE_PRIVATE).getBoolean("systemSpeech", false)
        if (!local && (!system || !SpeechRecognizer.isRecognitionAvailable(this))) {
            status.text = "No offline speech. Check Settings or type."
            return
        }
        val speech = runCatching {
            if (Build.VERSION.SDK_INT >= 31 && local) SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
            else SpeechRecognizer.createSpeechRecognizer(this)
        }.getOrElse {
            status.text = "Speech unavailable. You can type."
            return
        }
        recognizer = speech
        mic.contentDescription = "Stop"
        mic.setImageResource(R.drawable.ic_stop)
        status.text = "Starting microphone…"
        speech.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) { if (speech === recognizer) status.text = "Listening…" }
            override fun onResults(results: Bundle?) {
                if (recognizer !== speech) return
                val words = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
                if (words.isNullOrBlank()) onError(SpeechRecognizer.ERROR_NO_MATCH) else runWords(words)
            }
            override fun onError(error: Int) {
                if (speech !== recognizer) return
                cancelSpeech()
                status.text = "No speech result. Try again or type."
            }
            override fun onBeginningOfSpeech() = Unit
            override fun onEndOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) = Unit
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onPartialResults(partialResults: Bundle?) = Unit
            override fun onEvent(eventType: Int, params: Bundle?) = Unit
        })
        speech.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "en-US")
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        })
    }

    private fun settings() {
        cancelSpeech()
        inSettings = true
        getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(frame.windowToken, 0)
        val prefs = getSharedPreferences("control", MODE_PRIVATE)
        val config = store.load()
        val content = panel()
        fun gap() = content.addView(Space(this), -1, dp(8))
        fun note(message: String) = content.addView(label(message, true))
        fun option(name: String, key: String) = content.addView(CheckBox(this).apply {
            text = name
            textSize = 15f
            minHeight = dp(48)
            setTextColor(getColor(R.color.ink))
            buttonTintList = android.content.res.ColorStateList.valueOf(getColor(R.color.signal))
            isChecked = prefs.getBoolean(key, false)
            setOnCheckedChangeListener { _, enabled -> prefs.edit().putBoolean(key, enabled).apply() }
        })
        content.addView(line().apply {
            flex(label("Flick settings").apply { textSize = 20f })
            addView(icon("Close settings", R.drawable.ic_close) { close() })
        })
        note("Accessibility lets Flick read and use visible controls. Offline commands stay here. With a model, Flick sends your request and visible text from enabled apps to that server. Leave private apps off.")
        content.addView(button(if (task == null) "Continue to Accessibility" else "Phone control is on") {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }, -1, -2)
        if (task == null) note("Choose Flick phone control, then turn it on. If already on after an update, switch it off and on again.")
        gap()
        content.addView(label("Model"))
        val choices = RadioGroup(this)
        val url = field("Base URL ending in /v1", config.endpoint)
        val name = field("Model name", config.model)
        val key = field("API key (optional)", secret = true)
        val details = line(true).apply {
            addView(label("Save to share requests and visible app text with this model. Use HTTPS for keys. Home HTTP has no encryption and accepts no key. A blank key keeps this server’s saved key. Save Offline to clear it.", true))
            listOf(url, name, key).forEach { addView(it); addView(Space(context), -1, dp(6)) }
        }
        ProviderKind.entries.forEach { kind ->
            choices.addView(RadioButton(this).apply {
                id = View.generateViewId()
                tag = kind
                text = kind.label
                minHeight = dp(46)
                setTextColor(getColor(R.color.ink))
                buttonTintList = android.content.res.ColorStateList.valueOf(getColor(R.color.signal))
                isChecked = kind == config.kind
            })
        }
        fun selected() = choices.findViewById<RadioButton>(choices.checkedRadioButtonId).tag as ProviderKind
        fun update() { details.visibility = if (selected() == ProviderKind.LOCAL) View.GONE else View.VISIBLE }
        choices.setOnCheckedChangeListener { _, _ -> update() }
        update()
        content.addView(choices)
        content.addView(details)
        content.addView(button("Save model", true) {
            val next = ProviderConfig(selected(), url.text.toString().trim(), name.text.toString().trim())
            runCatching { store.save(next, key.text.toString()) }.onSuccess {
                close()
                status.text = next.kind.label
            }.onFailure { url.error = "Check the server URL, model name and key." }
        }, -1, -2)
        gap()
        content.addView(label("Quick access"))
        if (Build.VERSION.SDK_INT >= 33) {
            content.addView(button("Add Quick Settings tile") {
                getSystemService(StatusBarManager::class.java).requestAddTileService(
                    ComponentName(this@MainActivity, FlickTile::class.java), "Flick",
                    Icon.createWithResource(this@MainActivity, R.drawable.ic_mark), mainExecutor
                ) { }
            }, -1, -2)
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                gap()
                content.addView(button("Show Stop in notifications") {
                    notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
                }, -1, -2)
            }
        } else note("Edit Quick Settings and drag Flick into the panel.")
        option("Allow system speech when offline speech is missing", "systemSpeech")
        note("System speech may send audio to your phone’s speech provider.")
        content.addView(label("Apps Flick can read"))
        note("Settings is included. Choose other apps carefully. Keep banks, wallets and password managers off.")
        launchers().filter { it.packageId != "com.android.settings" }.forEach { option(it.title, it.packageId) }
        val approvals = getSharedPreferences("approvals", MODE_PRIVATE)
        if (approvals.all.isNotEmpty()) content.addView(button("Forget all saved approvals") {
            approvals.edit().clear().apply()
            settings()
        }, -1, -2)
        display(content)
    }
}

class FlickTile : TileService() {
    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        val open = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(open)
        }
    }
}
