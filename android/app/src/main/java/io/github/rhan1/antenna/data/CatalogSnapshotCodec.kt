package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.*
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.zip.CRC32
import java.util.zip.CheckedInputStream
import java.util.zip.CheckedOutputStream
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.AbstractEncoder
import kotlinx.serialization.encoding.CompositeEncoder
import kotlinx.serialization.modules.EmptySerializersModule

/** Streamed, versioned built snapshot. No JSON trees or raw catalog parsing on a warm launch.
 * All fields (including defaults) are positional, so model changes must bump VERSION.
 */
@OptIn(ExperimentalSerializationApi::class)
internal object CatalogSnapshotCodec {
    private const val MAGIC = 0x414E5443
    private const val VERSION = 2
    private const val MAX_ITEMS = 1_000_000
    private const val MAX_STRING_BYTES = 8 * 1024 * 1024

    fun write(snapshot: CatalogStore.Snapshot, output: OutputStream) {
        val checksum = CRC32()
        val data = DataOutputStream(CheckedOutputStream(output, checksum).buffered(64 * 1024))
        data.writeInt(MAGIC)
        data.writeInt(VERSION)
        Writer(data).encodeSerializableValue(CatalogStore.Snapshot.serializer(), snapshot)
        data.flush()
        val value = checksum.value
        data.writeLong(value)
        data.flush()
    }

    fun read(input: InputStream, size: Long): CatalogStore.Snapshot {
        require(size >= 16) { "Truncated catalog cache" }
        val checksum = CRC32()
        // Buffer above the checksum to avoid a native CRC update for every primitive byte.
        // Limit read-ahead to the payload so the trailing checksum is not included in itself.
        val data = DataInputStream(CheckedInputStream(PayloadInput(input, size - 8), checksum).buffered(64 * 1024))
        require(data.readInt() == MAGIC) { "Unsupported catalog cache" }
        val version = data.readInt()
        require(version in 1..VERSION) { "Unsupported catalog cache" }
        val snapshot = Reader(data).snapshot(version)
        require(data.read() == -1) { "Trailing catalog payload" }
        require(DataInputStream(input).readLong() == checksum.value && input.read() == -1) { "Corrupt catalog cache" }
        require(snapshot.catalog.fetchedAtMillis != null && snapshot.catalog.fetchedAtMillis == snapshot.directory.fetchedAtMillis) {
            "Incomplete catalog cache"
        }
        return snapshot
    }

    private class PayloadInput(private val input: InputStream, private var remaining: Long) : InputStream() {
        override fun read(): Int {
            if (remaining == 0L) return -1
            return input.read().also { if (it >= 0) remaining-- }
        }
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            if (length == 0) return 0
            if (remaining == 0L) return -1
            return input.read(bytes, offset, minOf(length.toLong(), remaining).toInt()).also {
                if (it > 0) remaining -= it
            }
        }
    }

    private class Writer(private val data: DataOutputStream) : AbstractEncoder() {
        override val serializersModule = EmptySerializersModule()
        override fun shouldEncodeElementDefault(descriptor: SerialDescriptor, index: Int) = true
        override fun beginStructure(descriptor: SerialDescriptor): CompositeEncoder = this
        override fun beginCollection(descriptor: SerialDescriptor, collectionSize: Int): CompositeEncoder {
            data.writeInt(collectionSize)
            return this
        }
        override fun encodeNull() = data.writeBoolean(false)
        override fun encodeNotNullMark() = data.writeBoolean(true)
        override fun encodeBoolean(value: Boolean) = data.writeBoolean(value)
        override fun encodeByte(value: Byte) = data.writeByte(value.toInt())
        override fun encodeShort(value: Short) = data.writeShort(value.toInt())
        override fun encodeInt(value: Int) = data.writeInt(value)
        override fun encodeLong(value: Long) = data.writeLong(value)
        override fun encodeFloat(value: Float) = data.writeFloat(value)
        override fun encodeDouble(value: Double) = data.writeDouble(value)
        override fun encodeChar(value: Char) = data.writeChar(value.code)
        override fun encodeEnum(enumDescriptor: SerialDescriptor, index: Int) = data.writeInt(index)
        override fun encodeString(value: String) {
            val bytes = value.toByteArray(Charsets.UTF_8)
            require(bytes.size <= MAX_STRING_BYTES)
            data.writeInt(bytes.size)
            data.write(bytes)
        }
    }

    /** Direct schema decoding avoids serializer dispatch for every field on a cold Android VM. */
    private class Reader(private val data: DataInputStream) {
        private fun count(): Int = data.readInt().also { require(it in 0..MAX_ITEMS) }
        private inline fun <T> rows(read: () -> T): List<T> = List(count()) { read() }
        private inline fun <T> optional(read: () -> T): T? = if (data.readBoolean()) read() else null
        private fun text(): String {
            val size = data.readInt()
            require(size in 0..MAX_STRING_BYTES) { "Invalid cache string size" }
            return ByteArray(size).also { data.readFully(it) }.toString(Charsets.UTF_8)
        }
        private fun texts() = rows { text() }
        private fun named() = DirectoryNamedCode(text(), text())
        private fun source() = StreamSource(text(), optional { text() }, optional { text() },
            optional { text() }, optional { text() }, texts())
        private fun channel() = Channel(text(), text(), texts(), optional { text() }, texts(),
            optional { text() }, rows { source() }, optional { text() }, data.readBoolean())
        private fun streamDetails() = StreamDetails(text(), optional { text() }, texts(), optional { text() },
            optional { text() }, optional { text() })
        private fun details() = ChannelDetails(texts(), optional { text() }, texts(), optional { text() },
            optional { text() }, optional { text() }, rows { named() }, rows { named() }, texts(), texts(),
            optional { text() }, optional { text() }, optional { text() }, optional { text() }, optional { text() },
            optional { data.readBoolean() }, optional { text() }, texts(), rows { streamDetails() })
        private inline fun <T> mapping(read: () -> T): Map<String, T> {
            val size = count()
            return LinkedHashMap<String, T>(size).also { map -> repeat(size) { map[text()] = read() } }
        }
        private fun subdivisionNode() = DirectoryIndex.SubdivisionNode(text(), text(), data.readInt())
        private fun countryNode() = DirectoryIndex.CountryNode(text(), text(), text(), data.readInt(), rows { subdivisionNode() })
        private fun regionNode() = DirectoryIndex.RegionNode(text(), text(), data.readInt(), rows { countryNode() })
        fun snapshot(version: Int): CatalogStore.Snapshot {
            val catalog = Catalog(rows { channel() }, rows { CatalogCategory(text(), text()) },
                rows { CatalogCountry(text(), text(), text()) }, optional { data.readLong() })
            val directory = DirectoryData(mapping { details() }, rows { DirectoryRegion(text(), text(), texts()) },
                rows { DirectorySubdivision(text(), text(), text()) }, rows { named() },
                rows { DirectoryTimeZone(text(), text(), texts()) }, optional { data.readLong() })
            val index = if (version >= 2) DirectoryIndex(rows { regionNode() }, countryNode(), mapping { countryNode() })
                else DirectoryIndex.build(catalog.channels, directory, catalog.countries)
            return CatalogStore.Snapshot(catalog, directory, index)
        }
    }
}
