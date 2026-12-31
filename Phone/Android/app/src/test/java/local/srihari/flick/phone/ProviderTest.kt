package local.srihari.flick.phone

import kotlinx.coroutines.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

class ProviderTest {
    private fun own(base: String) = ProviderConfig(ProviderKind.SERVER, base, "local")
    @Test fun protectSecretsAndDestinations() {
        listOf("http://example.org", "https://key@server", "file:///tmp", "https://example.org?a=b", "https://example.org/#foo").forEach {
            assertTrue(runCatching { own(it).url() }.isFailure)
        }
        assertTrue(runCatching { own("http://127.0.0.1").copy(kind = ProviderKind.CLOUD).url() }.isFailure)
        assertEquals("https://server/v1/chat/completions", own("https://server/v1/").url().toString())
        listOf("http://10.0.2.2/v1", "http://192.168.1.4/v1", "http://printer.local/v1").forEach {
            assertTrue(own(it).url().toString().endsWith("/chat/completions"))
        }
    }
    @Test fun requestAndReply() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""{"choices":[{"message":{"content":"open Settings then tap Battery"}}]}"""))
            val steps = Planner.plan(own(server.url("/v1").newBuilder().host("127.0.0.1").build().toString()), "", "show power usage")
            assertEquals(listOf(Step.Open("Settings"), Step.Tap("Battery")), steps)
            val received = server.takeRequest()
            assertNull(received.getHeader("Authorization"))
            val body = JSONObject(received.body.readUtf8())
            assertEquals("show power usage", body.getJSONArray("messages").getJSONObject(1).getString("content"))
            assertFalse(body.has("screen"))
        }
    }
    @Test fun badResponsesFailClosed() = runBlocking {
        MockWebServer().use { server ->
            val config = own(server.url("/v1").newBuilder().host("127.0.0.1").build().toString())
            for (reply in listOf(MockResponse().setResponseCode(307).addHeader("Location", server.url("/other")),
                MockResponse().setBody("x".repeat(65537)), MockResponse().setBody("broken"),
                MockResponse().setBody("""{"choices":[{"message":{"content":"execute shell"}}]}"""))) {
                server.enqueue(reply)
                assertTrue(runCatching { Planner.plan(config, "", "help") }.isFailure)
            }
            assertEquals(4, server.requestCount)
        }
    }
    @Test fun stopDuringSlowResponse() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
            val request = launch(Dispatchers.IO) { Planner.plan(own(server.url("/v1").newBuilder().host("127.0.0.1").build().toString()), "", "show power") }
            assertNotNull(server.takeRequest(4, TimeUnit.SECONDS))
            withTimeout(2000) { request.cancelAndJoin() }
            assertTrue(request.isCancelled)
        }
    }
}
