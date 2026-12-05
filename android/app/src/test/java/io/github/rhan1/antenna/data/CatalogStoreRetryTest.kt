package io.github.rhan1.antenna.data

import java.net.UnknownHostException
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class CatalogStoreRetryTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun failedFirstDownloadRetriesWithoutWaitingForDailyRefresh() = runBlocking {
        var requests = 0
        var offline = true
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            requests++
            if (offline) throw UnknownHostException("Simulated offline first launch")
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
                .code(200).message("OK").body("[]".toResponseBody()).build()
        }.build()
        val store = CatalogStore(temporary.root, client)

        assertTrue(runCatching { store.refresh() }.exceptionOrNull() is UnknownHostException)
        assertEquals(1, requests)
        assertTrue(store.needsRefresh())

        offline = false
        store.refresh()
        assertEquals("All eleven catalog resources must be retried", 12, requests)
        assertFalse("A recovered download must save the catalog", store.needsRefresh())
    }
}
