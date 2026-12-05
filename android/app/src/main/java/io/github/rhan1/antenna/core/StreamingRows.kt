package io.github.rhan1.antenna.core

import java.io.InputStream
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.DecodeSequenceMode
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.decodeToSequence

internal val rowJson = Json { ignoreUnknownKeys = true }

/** The caller owns the stream. Retain only one JSON row; skip schema-invalid rows. */
@OptIn(ExperimentalSerializationApi::class)
internal inline fun <reified T> rows(input: InputStream): Sequence<T> =
    rowJson.decodeToSequence<JsonElement>(input, DecodeSequenceMode.ARRAY_WRAPPED)
        .mapNotNull { runCatching { rowJson.decodeFromJsonElement<T>(it) }.getOrNull() }
