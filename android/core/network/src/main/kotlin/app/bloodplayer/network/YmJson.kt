package app.bloodplayer.network

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

private val json = Json { ignoreUnknownKeys = true }

/** Парсинг строки в JsonObject (аналог JSONSerialization в Swift). */
fun String.toJsonObject(): JsonObject = json.parseToJsonElement(this).jsonObject

fun JsonObject.str(key: String): String? =
    (this[key] as? JsonPrimitive)?.let { if (it.isString) it.content else it.content }

fun JsonObject.int(key: String): Int? =
    (this[key] as? JsonPrimitive)?.content?.toIntOrNull()

fun JsonObject.bool(key: String): Boolean? =
    (this[key] as? JsonPrimitive)?.let {
        when (it.content.lowercase()) {
            "true", "1" -> true
            "false", "0" -> false
            else -> null
        }
    }

fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject

fun JsonObject.arr(key: String): JsonArray? = this[key] as? JsonArray

/** Строковое представление числа/строки (uid и т.п., могут быть большими). */
fun JsonElement?.idString(): String? = when (this) {
    is JsonPrimitive -> content
    else -> null
}
