package local.srihari.flick.phone

import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

enum class ProviderKind(val label: String) {
    LOCAL("Offline commands"), SERVER("My model server"), CLOUD("Hosted model")
}

data class ProviderConfig(val kind: ProviderKind, val endpoint: String, val model: String) {
    fun url() = endpoint.toHttpUrl().also {
        require(kind != ProviderKind.LOCAL && model.isNotBlank() && model.length <= 120)
        require(it.isHttps || (kind == ProviderKind.SERVER && it.host == "127.0.0.1"))
        require(it.username.isEmpty() && it.password.isEmpty() && it.query == null && it.fragment == null)
    }.newBuilder().addPathSegments("chat/completions").build()
}

/** Only the user's words leave the phone. Responses are proposals, never executable code. */
object Planner {
    private val client by lazy {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .callTimeout(30, TimeUnit.SECONDS).retryOnConnectionFailure(false).build()
    }
    private const val instructions = """Convert the user's request into one line of English phone commands.
Use only open APP, tap LABEL, type TEXT, scroll up, scroll down, read screen.
Join up to six steps with " then ". Example: open Settings then tap Battery
Open only the named app. Type must be last. If unsupported reply UNKNOWN. No commentary."""

    suspend fun plan(config: ProviderConfig, key: String, words: String): List<Step> {
        val messages = JSONArray()
            .put(JSONObject().put("role", "system").put("content", instructions))
            .put(JSONObject().put("role", "user").put("content", words))
        val body = JSONObject().put("model", config.model).put("messages", messages)
            .put("temperature", 0).put("max_tokens", 160).toString()
        val request = Request.Builder().url(config.url()).apply {
            if (key.isNotEmpty()) header("Authorization", "Bearer $key")
        }.post(body.toRequestBody("application/json".toMediaType())).build()
        val reply = suspendCancellableCoroutine<String> { continuation ->
            val call = client.newCall(request)
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) = continuation.resumeWithException(e)
                override fun onResponse(call: Call, response: Response) {
                    val answer = runCatching {
                        response.use {
                            if (!it.isSuccessful) throw IOException("HTTP ${it.code}")
                            val source = checkNotNull(it.body).source()
                            require(!source.request(65537))
                            JSONObject(source.readUtf8()).getJSONArray("choices").getJSONObject(0)
                                .getJSONObject("message").getString("content")
                        }
                    }
                    continuation.resumeWith(answer)
                }
            })
        }
        return Commands.parse(reply) ?: throw IllegalArgumentException("No usable plan")
    }
}
