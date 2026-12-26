package io.github.rhan1.antenna.data

import java.net.InetAddress
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.Request
import org.junit.Assert.assertEquals
import org.junit.Test

class HttpTest {
    /** Some channels answer only to the client name in the channel list; every other request names the app. */
    @Test fun aChannelsOwnClientNameIsSent() {
        MockWebServer().use { server ->
            server.start(InetAddress.getByName("127.0.0.1"), 0)
            repeat(2) { server.enqueue(MockResponse(code = 200)) }
            Http.client.newCall(Request.Builder().url(server.url("/")).header("User-Agent", "Channel Player/2").build()).execute().close()
            Http.client.newCall(Request.Builder().url(server.url("/")).build()).execute().close()
            assertEquals("Channel Player/2", server.takeRequest().headers["User-Agent"])
            assertEquals("Antenna/1.0 (Android)", server.takeRequest().headers["User-Agent"])
        }
    }
}
