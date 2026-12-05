package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.*
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import org.junit.Assert.*
import org.junit.Test

class CatalogSnapshotCodecTest {
    private val now = 123456789L
    private val channel = Channel("test@HD", "日本語 📺", listOf("Alternate"), "US", listOf("news"), "https://logo.test",
        listOf(StreamSource("https://stream.test", "Agent", "https://referrer.test", "1080p", "Live", listOf("geo"))), "test", true)
    private val details = ChannelDetails(listOf("Alt"), "Network", listOf("Owner"), "US", "US-CA", "City",
        listOf(DirectoryNamedCode("US", "United States")), listOf(DirectoryNamedCode("eng", "English")),
        listOf("news"), listOf("America/Los_Angeles"), "1080p", "2020", "2025", "replacement", "https://site.test", false,
        "HD", listOf("Other"), listOf(StreamDetails("https://stream.test", "1080p", listOf("geo"), "Live", "Agent", "Referrer")))
    private val snapshot = CatalogStore.Snapshot(
        Catalog(listOf(channel, Seed.channels.first()), listOf(CatalogCategory("news", "News")), listOf(CatalogCountry("US", "United States", "🇺🇸")), now),
        DirectoryData(mapOf(channel.id to details), listOf(DirectoryRegion("NA", "North America", listOf("US"))),
            listOf(DirectorySubdivision("US-CA", "US", "California")), listOf(DirectoryNamedCode("eng", "English")),
            listOf(DirectoryTimeZone("America/Los_Angeles", "-08:00", listOf("US"))), now))

    private fun bytes(value: CatalogStore.Snapshot = snapshot): ByteArray = ByteArrayOutputStream().also {
        CatalogSnapshotCodec.write(value, it)
    }.toByteArray()
    private fun read(bytes: ByteArray) = CatalogSnapshotCodec.read(ByteArrayInputStream(bytes), bytes.size.toLong())

    @Test fun completeBuiltSnapshotRoundTripsIncludingDefaultsAndUnicode() {
        assertEquals(snapshot, read(bytes()))
    }

    @Test fun largeStringsAreStreamedWithoutTheModifiedUtfLengthLimit() {
        val value = snapshot.copy(catalog = snapshot.catalog.copy(channels = listOf(channel.copy(name = "é".repeat(40_000)))))
        assertEquals(value, read(bytes(value)))
    }

    @Test fun checksumReadsAndWritesAreBatchedInsteadOfPerPrimitive() {
        val encoded = ByteArrayOutputStream()
        var singleWrites = 0
        var bulkWrites = 0
        CatalogSnapshotCodec.write(snapshot, object : OutputStream() {
            override fun write(value: Int) { singleWrites++; encoded.write(value) }
            override fun write(bytes: ByteArray, offset: Int, length: Int) {
                bulkWrites++
                encoded.write(bytes, offset, length)
            }
        })
        assertEquals(0, singleWrites)
        assertTrue(bulkWrites in 1..4)

        val input = ByteArrayInputStream(encoded.toByteArray())
        var singleReads = 0
        var bulkReads = 0
        val decoded = CatalogSnapshotCodec.read(object : InputStream() {
            override fun read(): Int { singleReads++; return input.read() }
            override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
                bulkReads++
                return input.read(bytes, offset, length)
            }
        }, encoded.size().toLong())
        assertEquals(snapshot, decoded)
        assertTrue(singleReads <= 9)
        assertTrue(bulkReads > 0)
    }

    @Test fun changedTruncatedAndAppendedSnapshotsAreRejected() {
        val original = bytes()
        val changed = original.copyOf().also { it[20] = (it[20].toInt() xor 1).toByte() }
        for (bad in listOf(changed, original.copyOf(original.size - 1), original + byteArrayOf(0))) {
            assertTrue(runCatching { read(bad) }.isFailure)
        }
        assertEquals(snapshot, read(original))
    }

    @Test fun unknownVersionsAndIncompletePairsAreRejected() {
        val unknown = bytes().also { it[7] = 99 }
        assertTrue(runCatching { read(unknown) }.isFailure)
        val incomplete = snapshot.copy(directory = snapshot.directory.copy(fetchedAtMillis = null))
        assertTrue(runCatching { read(bytes(incomplete)) }.isFailure)
    }
}
