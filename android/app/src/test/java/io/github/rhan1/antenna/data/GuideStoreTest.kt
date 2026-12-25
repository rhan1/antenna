package io.github.rhan1.antenna.data

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** Tests the real GuideStore against a fake HTTP server and a fake clock. */
class GuideStoreTest {
    private val root: File = Files.createTempDirectory("guide-store").toFile()
    private val start = System.currentTimeMillis() / 1000 * 1000
    private var clock = start
    private var online = true
    private val requests = CopyOnWriteArrayList<String>()

    private fun xmlFor(channel: String, title: String) =
        """<tv><programme channel="$channel" start="20260101000000 +0000" stop="20260101010000 +0000"><title>$title</title></programme></tv>"""

    private fun client(handler: (String) -> Pair<Int, ByteArray>): OkHttpClient = OkHttpClient.Builder().addInterceptor { chain ->
        val path = chain.request().url.encodedPath
        requests += path
        val (code, body) = handler(path)
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
            .code(code).message("test").body(body.toResponseBody()).build()
    }.build()

    private fun store(
        client: OkHttpClient,
        dir: File = root,
        wanted: (String) -> Set<String>? = { null },
        maxMemorySources: Int = GuideStore.MAX_MEMORY_SOURCES,
    ) = GuideStore(dir, client, online = { online }, now = { clock }, wantedChannels = wanted, maxMemorySources = maxMemorySources)

    private fun gzip(bytes: ByteArray): ByteArray = ByteArrayOutputStream().apply {
        GZIPOutputStream(this).use { it.write(bytes) }
    }.toByteArray()

    @After fun cleanUp() { root.deleteRecursively() }

    // tablet-6
    @Test fun offlineFailureIsNotRemembered() = runBlocking {
        var failNetwork = true
        val http = client {
            if (failNetwork) throw IOException("no network")
            200 to xmlFor("ch1", "Evening News").toByteArray()
        }
        val store = store(http)

        // Opened with no Wi-Fi: nothing saved as failed, immediate retry when online.
        online = false
        assertTrue(store.programs("PU", "ch1").isEmpty())
        assertEquals("nothing requested while offline", 0, requests.size)

        // Network drops mid-request: failure while offline is not remembered either.
        online = true
        val droppingHttp = client {
            online = false
            throw IOException("dropped mid-request")
        }
        assertTrue(store(droppingHttp).programs("PU", "ch1").isEmpty())

        // Reconnect 1 second later and look again (even after a restart).
        clock += 1_000L
        online = true
        failNetwork = false
        val recovered = store(http).programs("PU", "ch1")
        assertEquals(listOf("Evening News"), recovered.map { it.title })
    }

    // tablet-6
    @Test fun onlineFailureRetriesAfterFifteenMinutesAcrossRestart() = runBlocking {
        var fail = true
        val http = client {
            if (fail) 503 to ByteArray(0)
            else 200 to xmlFor("ch1", "Morning Show").toByteArray()
        }
        val first = store(http)
        assertTrue(first.programs("PU", "ch1").isEmpty())
        assertEquals(1, requests.size)

        // 14 minutes later, after a restart: still within the 15-minute cooldown.
        clock += 14 * 60 * 1000L
        fail = false
        val restarted = store(http)
        assertTrue("must wait 15 minutes before retrying", restarted.programs("PU", "ch1").isEmpty())
        assertEquals(1, requests.size)

        // 15 minutes after the failure: retries and loads the guide.
        clock += 60 * 1000L
        val loaded = restarted.programs("PU", "ch1")
        assertEquals(listOf("Morning Show"), loaded.map { it.title })
        assertEquals(2, requests.size)
    }

    // tablet-6
    @Test fun emptyOrErrorPageDoesNotOverwriteGoodGuide() = runBlocking {
        var serveErrorPage = false
        val http = client {
            if (serveErrorPage) 200 to "<html>Daily quota exceeded</html>".toByteArray()
            else 200 to xmlFor("ch1", "Good Show").toByteArray()
        }
        val store = store(http)
        assertEquals(listOf("Good Show"), store.programs("PU", "ch1").map { it.title })

        // Force a refresh after 24 hours; the host now returns a 200 HTML error page.
        clock += GuideStore.REFRESH + 1_000L
        serveErrorPage = true
        val duringOutage = store.programs("PU", "ch1")
        assertEquals("old good guide must survive a 200 error page", listOf("Good Show"), duringOutage.map { it.title })

        // Restarting must still load the old good guide from disk (not overwritten with HTML).
        val afterRestart = store(http).programs("PU", "ch1")
        assertEquals("disk file must not be overwritten with empty guide", listOf("Good Show"), afterRestart.map { it.title })
    }

    private fun directory(folder: String) =
        """[{"site":"i.mjh.nz","site_id":"$folder/channel#GBBA3300033C2"}]""".toByteArray()

    @Test fun folderSurvivesRestartAndIsRelearnedOnlyAfterFailure() = runBlocking {
        var folder = "first"
        val http = client { path ->
            when {
                path == "/api/guides.json" -> 200 to directory(folder)
                path.startsWith("/$folder/") -> 200 to xmlFor("ch1", folder).toByteArray()
                else -> 404 to ByteArray(0)
            }
        }
        assertEquals("first", store(http).programs("SG", "ch1").single().title)
        clock += GuideStore.REFRESH * 2
        assertEquals("first", store(http).programs("SU", "ch1").single().title)
        assertEquals(listOf("/api/guides.json", "/first/gb.xml.gz", "/first/us.xml.gz"), requests)
        folder = "second"
        assertEquals("second", store(http).programs("imjh-samsungtvplus-ca", "ch1").single().title)
        assertEquals(listOf("/first/ca.xml.gz", "/api/guides.json", "/second/ca.xml.gz"), requests.takeLast(3))
        assertEquals("second", store(http).programs("imjh-samsungtvplus-de", "ch1").single().title)
        assertEquals(2, requests.count { it == "/api/guides.json" })
        assertFalse(File(root, "catalog/guides.source.json").exists())
    }

    @Test fun failedFirstGuideDoesNotFetchTheSameDirectoryTwice() = runBlocking {
        val http = client { path ->
            if (path == "/api/guides.json") 200 to directory("current") else 503 to ByteArray(0)
        }
        assertTrue(store(http).programs("SG", "ch1").isEmpty())
        assertEquals(listOf("/api/guides.json", "/current/gb.xml.gz"), requests)
    }

    @Test fun upgradesOldDirectoryWithoutRedownloadingIt() = runBlocking {
        File(root, "catalog/guides.source.json").apply {
            parentFile!!.mkdirs()
            writeBytes(directory("legacy"))
            assertTrue(setLastModified(clock - GuideStore.REFRESH))
        }
        val http = client { 200 to xmlFor("ch1", "Saved").toByteArray() }
        assertEquals("Saved", store(http).programs("SG", "ch1").singleOrNull()?.title)
        assertEquals("Saved", store(http).programs("SU", "ch1").singleOrNull()?.title)
        assertEquals(listOf("/legacy/gb.xml.gz", "/legacy/us.xml.gz"), requests)
    }

    @Test fun savedGuideIsVisibleWhileOneRefreshRunsPerCountry() = runBlocking {
        clock = java.time.Instant.parse("2026-01-01T00:10:00Z").toEpochMilli()
        val started = CountDownLatch(2)
        val release = CountDownLatch(1)
        val http = client {
            started.countDown()
            check(release.await(10, TimeUnit.SECONDS))
            200 to xmlFor("ch1", "New").toByteArray()
        }
        val store = store(http)
        val codes = listOf("PU", "PG")
        for (code in codes) {
            File(root, "guides/$code.xml.gz").apply {
                writeBytes(gzip(xmlFor("ch1", "Saved").toByteArray()))
                assertTrue(setLastModified(clock - GuideStore.REFRESH))
            }
        }
        val reads = codes.map { code -> async(Dispatchers.Default) { store.programs(code, "ch1") } }
        try {
            assertTrue("both downloads started", started.await(3, TimeUnit.SECONDS))
            for (read in reads) {
                assertEquals("Saved", withTimeoutOrNull(1500) { read.await().single().title })
            }
            assertEquals("Saved", withTimeoutOrNull(1500) { store.programs("PU", "ch1").single().title })
        } finally {
            release.countDown()
        }
        for (code in codes) {
            kotlinx.coroutines.withTimeout(3000) {
                while (store.programs(code, "ch1").single().title != "New") kotlinx.coroutines.yield()
            }
        }
        assertEquals(2, requests.size)
    }

    // tablet-6
    @Test fun slowGuideDoesNotBlockOtherGuides() = runBlocking {
        val slowStarted = CountDownLatch(1)
        val releaseSlow = CountDownLatch(1)
        val http = client { path ->
            if (path.endsWith("/us.xml.gz")) {
                slowStarted.countDown()
                releaseSlow.await(5, TimeUnit.SECONDS)
                200 to xmlFor("us1", "US News").toByteArray()
            } else {
                200 to xmlFor("gb1", "UK News").toByteArray()
            }
        }
        val store = store(http)
        val slowJob = async(Dispatchers.Default) { store.programs("PU", "us1") }
        assertTrue("slow download started", slowStarted.await(3, TimeUnit.SECONDS))

        val fastResult = withTimeoutOrNull(2_000L) { async(Dispatchers.Default) { store.programs("PG", "gb1") }.await() }
        releaseSlow.countDown()
        val slowResult = slowJob.await()

        assertNotNull("fast guide must not wait behind a slow guide", fastResult)
        assertEquals(listOf("UK News"), fastResult!!.map { it.title })
        assertEquals(listOf("US News"), slowResult.map { it.title })
    }

    // tablet-12, speed-7
    @Test fun keepsOnlyWantedChannelsInMemory() = runBlocking {
        val xml = buildString {
            append("<tv>")
            append("""<programme channel="wanted" start="20260101000000 +0000" stop="20260101010000 +0000"><title>Keep 1</title></programme>""")
            append("""<programme channel="wanted" start="20260101010000 +0000" stop="20260101020000 +0000"><title>Keep 2</title></programme>""")
            for (i in 0 until 50) {
                append("""<programme channel="extra-$i" start="20260101000000 +0000" stop="20260101010000 +0000"><title>Drop $i</title></programme>""")
            }
            append("</tv>")
        }.toByteArray()
        val http = client { 200 to gzip(xml) }
        val wanted: (String) -> Set<String> = { setOf("wanted") }

        val first = store(http, wanted = wanted)
        assertEquals(listOf("Keep 1", "Keep 2"), first.programs("PU", "wanted").map { it.title })
        assertEquals("only wanted channel programs stay in memory", 2, first.cachedProgramCount())
        assertTrue("unwanted channel must not be kept in memory", first.programs("PU", "extra-0").isEmpty())

        // Reloading from disk after restart must also filter to wanted channels.
        val restarted = store(http, wanted = wanted)
        assertEquals(listOf("Keep 1", "Keep 2"), restarted.programs("PU", "wanted").map { it.title })
        assertEquals("disk reload must keep only wanted channels", 2, restarted.cachedProgramCount())
    }

    // tablet-12
    @Test fun dropsOldestSourcesFromMemoryAndReloadsFromDisk() = runBlocking {
        val http = client { path ->
            val label = path.substringAfterLast('/')
            200 to gzip(xmlFor("ch", "Show $label").toByteArray())
        }
        val store = store(http, maxMemorySources = 3)
        assertEquals(listOf("Show us.xml.gz"), store.programs("PU", "ch").map { it.title })
        assertEquals(listOf("Show gb.xml.gz"), store.programs("PG", "ch").map { it.title })
        assertEquals(listOf("Show unitedkingdom.xml.gz"), store.programs("O", "ch").map { it.title })
        // Touch PU so PG becomes the oldest-used source in memory.
        assertEquals(listOf("Show us.xml.gz"), store.programs("PU", "ch").map { it.title })
        assertEquals(listOf("Show gb.xml.gz"), store.programs("XG", "ch").map { it.title })

        assertEquals("oldest source must be evicted from memory", setOf("PU", "O", "XG"), store.loadedSourceCodes())

        // Reading PG again must reload from disk without downloading again.
        val before = requests.size
        assertEquals(listOf("Show gb.xml.gz"), store.programs("PG", "ch").map { it.title })
        assertEquals("evicted source reloads from disk without network", before, requests.size)
        assertEquals(setOf("PU", "XG", "PG"), store.loadedSourceCodes())
    }

    // speed-7
    @Test fun savesPackedGzipFileOnDisk() = runBlocking {
        val xml = buildString {
            append("<tv>")
            repeat(50) { i ->
                append("""<programme channel="ch1" start="20260101000000 +0000" stop="20260101010000 +0000"><title>Repeated Program Title $i</title><desc>Long repeated description for compression check</desc></programme>""")
            }
            append("</tv>")
        }.toByteArray()
        val http = client { path ->
            if (path.endsWith("/us.xml.gz")) 200 to gzip(xml) else 200 to xml
        }
        val store = store(http)
        assertEquals(50, store.programs("PU", "ch1").size)
        assertEquals(50, store.programs("PG", "ch1").size)

        val gzPU = File(root, "guides/PU.xml.gz")
        val gzPG = File(root, "guides/PG.xml.gz")
        assertTrue("gzipped download must be saved as .xml.gz", gzPU.isFile)
        assertFalse("unpacked .xml must not be written", File(root, "guides/PU.xml").exists())
        assertTrue("plain XML download must also be saved packed as .xml.gz", gzPG.isFile)
        assertFalse("unpacked .xml must not be written for plain download", File(root, "guides/PG.xml").exists())

        val headerPU = gzPU.readBytes()
        val headerPG = gzPG.readBytes()
        assertEquals(0x1f.toByte(), headerPU[0]); assertEquals(0x8b.toByte(), headerPU[1])
        assertEquals(0x1f.toByte(), headerPG[0]); assertEquals(0x8b.toByte(), headerPG[1])
        assertTrue("packed file must be smaller than unpacked XML", gzPU.length() < xml.size)
        assertTrue("packed plain XML must be smaller than unpacked XML", gzPG.length() < xml.size)
    }
}
