package local.srihari.flick.phone

import kotlinx.coroutines.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.json.JSONObject
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

class ProviderTest {
    private fun own(base: String) = ProviderConfig(ProviderKind.SERVER, base, "local")
    @Test fun protectSecretsAndDestinations() {
        listOf("http://10.1.2.3.example.org", "http://10.257.0.1", "http://172.32.0.1", "http://172.15.0.1", "http://192.169.0.1", "http://example.org", "https://key@server", "file:///tmp", "https://example.org?a=b", "https://example.org/#foo").forEach {
            assertTrue(runCatching { own(it).url() }.isFailure)
        }
        assertTrue(runCatching { own("http://127.0.0.1").copy(kind = ProviderKind.CLOUD).url() }.isFailure)
        assertEquals("https://server/v1/chat/completions", own("https://server/v1/").url().toString())
        listOf("http://10.0.2.2/v1", "http://192.168.1.4/v1", "http://printer.local/v1").forEach {
            assertTrue(own(it).url().toString().endsWith("/chat/completions"))
        }
    }
    @Test fun keysOnlyOnTls() {
        val hosted = own("https://example.org/v1").copy(kind = ProviderKind.CLOUD)
        assertEquals("Bearer stub", Planner.request(hosted, "stub", JSONArray()).header("Authorization"))
        assertTrue(runCatching { Planner.request(own("http://printer.local/v1"), "stub", JSONArray()) }.isFailure)
    }

    private fun local(server: MockWebServer) = own(server.url("/v1").newBuilder().host("127.0.0.1").build().toString())

    @Test fun streamWaitsForCompleteDecision() = runBlocking {
        MockWebServer().use { server ->
            val chunks = listOf("{\"tool\":", "\"open\",\"app\":\"Settings\"}").joinToString("") {
                "data: {\"choices\":[{\"delta\":{\"content\":" + JSONObject.quote(it) + "}}]}\n\n"
            }
            val response = { suffix: String -> MockResponse().setHeader("Content-Type", "text/event-stream")
                .setBody(chunks + suffix) }
            server.enqueue(response("data: [DONE]\n\n"))
            var count = 0
            val result = Planner.decide(local(server), "", "show power usage", "", null, "") { count++ }
            assertEquals("Settings", result.app)
            assertEquals(1, count)
            val request = server.takeRequest()
            assertNull(request.getHeader("Authorization"))
            assertTrue(JSONObject(request.body.readUtf8()).getBoolean("stream"))
            server.enqueue(response(""))
            assertTrue(runCatching { Planner.decide(local(server), "", "power", "", null, "") }.isFailure)
        }
    }
    @Test fun badResponsesFailClosed() = runBlocking {
        MockWebServer().use { server ->
            val config = local(server)
            for (reply in listOf(MockResponse().setResponseCode(307).addHeader("Location", server.url("/other")),
                MockResponse().setBody("x".repeat(65537)), MockResponse().setBody("broken"),
                MockResponse().setBody("""{"choices":[{"message":{"content":"execute shell"}}]}"""))) {
                server.enqueue(reply)
                assertTrue(runCatching { Planner.decide(config, "", "help", "", null, "") }.isFailure)
            }
            assertEquals(4, server.requestCount)
        }
    }
    @Test fun stopDuringSlowResponse() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
            val request = launch(Dispatchers.IO) { Planner.decide(local(server), "", "show power", "", null, "") }
            assertNotNull(server.takeRequest(4, TimeUnit.SECONDS))
            withTimeout(2000) { request.cancelAndJoin() }
            assertTrue(request.isCancelled)
        }
    }
}
