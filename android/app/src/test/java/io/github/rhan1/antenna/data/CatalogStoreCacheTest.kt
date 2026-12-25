package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.*
import java.io.File
import java.net.UnknownHostException
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.encodeToStream
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

@OptIn(ExperimentalSerializationApi::class)
class CatalogStoreCacheTest {
    @get:Rule val temporary = TemporaryFolder()
    private var requests = 0
    private var offline = false
    private var badAnswer = false
    private val client = OkHttpClient.Builder().addInterceptor { chain ->
        requests++
        if (offline) throw UnknownHostException("Simulated offline refresh")
        val body = when (chain.request().url.pathSegments.last()) {
            "channels.json" -> """[{"id":"CNN.us","name":"CNN","country":"US","categories":["news"]}]"""
            "feeds.json" -> """[{"channel":"CNN.us","id":"SD","name":"SD"}]"""
            "streams.json" -> """[{"channel":"CNN.us","feed":"SD","url":"https://stream.test/live.m3u8"}]"""
            else -> "[]"
        }
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
            .code(if (badAnswer) 503 else 200).message("OK").body(body.toResponseBody()).build()
    }.build()
    private val binary get() = File(temporary.root, "built-v2.bin")

    @Test fun dailyCatalogSkipsTheGuideDirectory() = runBlocking {
        CatalogStore(temporary.root, client).refresh()
        assertTrue(File(temporary.root, "channels.source.json").isFile)
        assertFalse(File(temporary.root, "guides.source.json").exists())
        assertEquals(10, requests)
    }

    @Test fun warmLaunchUsesCompleteBuiltSnapshotWithoutSourceFilesOrNetwork() = runBlocking {
        val original = CatalogStore(temporary.root, client).refresh()
        assertTrue(original.catalog.channels.any { it.id == "CNN.us@SD" })
        assertEquals(10, requests)
        temporary.root.listFiles()!!.filter { it.name.endsWith(".source.json") }.forEach { it.delete() }
        offline = true
        val warm = CatalogStore(temporary.root, client)
        assertEquals(original, warm.loadCached())
        assertFalse(warm.needsRefresh())
        assertEquals(original, warm.refresh())
        assertEquals("No raw downloads or builders are needed on a warm launch", 10, requests)
    }

    @Test fun corruptSnapshotBypassesBackoffAndRebuilds() = runBlocking {
        CatalogStore(temporary.root, client).refresh()
        binary.writeBytes(byteArrayOf(0))
        val next = CatalogStore(temporary.root, client)
        assertNull(next.loadCached())
        assertTrue(next.needsRefresh())
        next.refresh()
        assertEquals(20, requests)
        assertNotNull(CatalogStore(temporary.root, client).loadCached())
    }

    @Test fun missingSnapshotBypassesBackoffAndRebuilds() = runBlocking {
        CatalogStore(temporary.root, client).refresh()
        assertTrue(binary.delete())
        val next = CatalogStore(temporary.root, client)
        assertTrue(next.needsRefresh())
        next.refresh()
        assertEquals(20, requests)
    }

    @Test fun staleSnapshotRefreshesAndABadServerAnswerIsAskedOncePerDay() = runBlocking {
        val original = CatalogStore(temporary.root, client).refresh()
        val old = System.currentTimeMillis() - CatalogStore.REFRESH_MILLIS - 10_000
        val stale = original.copy(catalog = original.catalog.copy(fetchedAtMillis = old), directory = original.directory.copy(fetchedAtMillis = old))
        binary.outputStream().buffered().use { CatalogSnapshotCodec.write(stale, it) }
        File(temporary.root, "last-attempt").setLastModified(old)
        badAnswer = true
        val next = CatalogStore(temporary.root, client)
        assertTrue(next.needsRefresh())
        assertTrue(runCatching { next.refresh() }.exceptionOrNull() is IllegalStateException)
        assertEquals(11, requests)
        assertEquals(stale, CatalogStore(temporary.root, client).refresh())
        assertEquals(11, requests)
    }

    @Test fun successfulDailyRefreshReplacesTheSnapshotOnce() = runBlocking {
        val original = CatalogStore(temporary.root, client).refresh()
        val old = System.currentTimeMillis() - CatalogStore.REFRESH_MILLIS - 10_000
        val stale = original.copy(catalog = original.catalog.copy(fetchedAtMillis = old), directory = original.directory.copy(fetchedAtMillis = old))
        binary.outputStream().buffered().use { CatalogSnapshotCodec.write(stale, it) }
        File(temporary.root, "last-attempt").setLastModified(old)
        val next = CatalogStore(temporary.root, client)
        val refreshed = next.refresh()
        assertTrue(refreshed.catalog.fetchedAtMillis!! > old)
        assertEquals(20, requests)
        val warm = CatalogStore(temporary.root, client)
        assertEquals(refreshed, warm.loadCached())
        assertEquals(refreshed, warm.refresh())
        assertEquals(20, requests)
    }

    @Test fun legacyBuiltJsonMigratesOnceWithoutResettingFreshness() {
        val old = System.currentTimeMillis() - CatalogStore.REFRESH_MILLIS - 10_000
        val catalog = Catalog(Seed.channels, fetchedAtMillis = old)
        val directory = DirectoryData(fetchedAtMillis = old)
        File(temporary.root, "catalog.json").outputStream().use { Json.encodeToStream(catalog, it) }
        File(temporary.root, "directory.json").outputStream().use { Json.encodeToStream(directory, it) }
        val store = CatalogStore(temporary.root, client)
        assertNotNull(store.loadCached())
        assertTrue(binary.isFile)
        assertTrue(store.needsRefresh())
        File(temporary.root, "catalog.json").writeText("invalid")
        File(temporary.root, "directory.json").writeText("invalid")
        assertEquals(store.loadCached(), CatalogStore(temporary.root, client).loadCached())
        assertEquals(0, requests)
    }
}
