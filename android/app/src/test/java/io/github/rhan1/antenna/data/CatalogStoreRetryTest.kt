package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.Catalog
import io.github.rhan1.antenna.core.DirectoryData
import io.github.rhan1.antenna.core.Seed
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
        assertEquals("All ten catalog resources must be retried", 11, requests)
        assertFalse("A recovered download must save the catalog", store.needsRefresh())
    }

    @Test fun aSavedListIsRefreshedOnceTheInternetIsBack() = runBlocking {
        var requests = 0
        var offline = true
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            requests++
            if (offline) throw UnknownHostException("Simulated offline")
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
                .code(200).message("OK").body("[]".toResponseBody()).build()
        }.build()
        val old = System.currentTimeMillis() - CatalogStore.REFRESH_MILLIS - 1
        val saved = CatalogStore.Snapshot(Catalog(Seed.channels, fetchedAtMillis = old), DirectoryData(fetchedAtMillis = old))
        temporary.root.resolve("built-v2.bin").outputStream().use { CatalogSnapshotCodec.write(saved, it) }
        val store = CatalogStore(temporary.root, client)
        assertTrue(store.needsRefresh())
        assertTrue(runCatching { store.refresh() }.exceptionOrNull() is UnknownHostException)
        offline = false
        store.refresh()
        assertEquals(11, requests)
        assertFalse(store.needsRefresh())
    }
}
