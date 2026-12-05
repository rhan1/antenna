package io.github.rhan1.antenna.core

import java.io.InputStream
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.DecodeSequenceMode
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.serializer
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.decodeToSequence

internal val rowJson = Json { ignoreUnknownKeys = true }

/** The caller owns the stream. Retain only one JSON row; skip schema-invalid rows. */
@OptIn(ExperimentalSerializationApi::class)
internal inline fun <reified T> rows(input: InputStream): Sequence<T> = rowsMatching(input) { true }

internal inline fun <reified T> rowsForIds(input: InputStream, field: String, ids: Set<String>): Sequence<T> =
    rowsMatching(input) { ((it as? JsonObject)?.get(field) as? JsonPrimitive)?.contentOrNull in ids }

@OptIn(ExperimentalSerializationApi::class)
internal inline fun <reified T> rowsMatching(input: InputStream, crossinline include: (JsonElement) -> Boolean): Sequence<T> {
    val serializer = rowJson.serializersModule.serializer<T>()
    return rowJson.decodeToSequence<JsonElement>(input, DecodeSequenceMode.ARRAY_WRAPPED)
        .filter { include(it) }
        .mapNotNull { runCatching { rowJson.decodeFromJsonElement(serializer, it) }.getOrNull() }
}
