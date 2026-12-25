package org.json

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject

/** Android's own class answers with empty values in unit tests; this one keeps the few text values the settings store. */
class JSONObject() {
    private val values = linkedMapOf<String, JsonElement>()
    constructor(text: String) : this() { values.putAll(Json.parseToJsonElement(text).jsonObject) }
    fun keys(): Iterator<String> = values.keys.toList().iterator()
    fun opt(name: String): Any? = (values[name] as? JsonPrimitive)?.contentOrNull
    fun put(name: String, value: Any?): JSONObject = apply { values[name] = JsonPrimitive(value as String) }
    override fun toString() = JsonObject(values).toString()
}
