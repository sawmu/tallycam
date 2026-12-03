package org.tallycam.android

import com.google.gson.Strictness
import com.google.gson.stream.JsonReader
import com.google.gson.stream.JsonToken
import kotlinx.serialization.json.*
import java.time.Instant

/** The existing v1 schema has disjoint oneOf alternatives and a closed set of keywords. */
internal object Wire {
    private val schema = Wire::class.java.getResourceAsStream("/schema.json")!!.bufferedReader().use {
        Json.parseToJsonElement(it.readText()).jsonObject
    }
    private val branches = schema.list("oneOf").associateBy {
        it.getValue("properties").jsonObject.getValue("type").jsonObject.string("const")
    }
    private val definitions = schema.getValue("\$defs").jsonObject
    private val integer = Regex("0|[1-9][0-9]*")

    private fun parse(r: JsonReader, depth: Int): JsonElement {
        require(depth <= 16)
        return when (r.peek()) {
            JsonToken.BEGIN_OBJECT -> buildJsonObject {
                r.beginObject()
                while (r.hasNext()) {
                    val key = r.nextName()
                    require(put(key, parse(r, depth + 1)) == null)
                }
                r.endObject()
            }
            JsonToken.BEGIN_ARRAY -> buildJsonArray {
                r.beginArray()
                while (r.hasNext()) add(parse(r, depth + 1))
                r.endArray()
            }
            JsonToken.NULL -> { r.nextNull(); JsonNull }
            JsonToken.STRING -> JsonPrimitive(r.nextString())
            JsonToken.BOOLEAN -> JsonPrimitive(r.nextBoolean())
            JsonToken.NUMBER -> {
                val raw = r.nextString()
                require(integer.matches(raw))
                JsonPrimitive(raw.toLong().also { require(it <= 9007199254740991L) })
            }
            else -> error("Invalid token")
        }
    }

    private fun matchesObject(value: JsonObject, rule: JsonObject): Boolean {
        val props = rule["properties"]?.jsonObject.orEmpty()
        if (rule["additionalProperties"] == JsonPrimitive(false) && !props.keys.containsAll(value.keys)) return false
        if (rule["required"]?.jsonArray?.any { it.jsonPrimitive.content !in value } == true) return false
        return value.all { (key, field) -> props[key]?.let { matches(field, it.jsonObject) } ?: true }
    }

    private fun matches(v: JsonElement, r: JsonObject): Boolean {
        r["\$ref"]?.let { return matches(v, definitions.getValue(it.jsonPrimitive.content.substringAfterLast('/')).jsonObject) }
        r["const"]?.let { return v == it }
        r["enum"]?.let { return v in it.jsonArray }
        r["oneOf"]?.let { return it.jsonArray.any { choice -> matches(v, choice.jsonObject) } }
        fun limit(key: String, fallback: Long) = r[key]?.jsonPrimitive?.long ?: fallback
        return when (r.string("type")) {
            "object" -> v is JsonObject && matchesObject(v, r)
            "array" -> v is JsonArray && v.size >= limit("minItems", 0) &&
                (r["uniqueItems"] != JsonPrimitive(true) || v.toSet().size == v.size) &&
                v.all { matches(it, r.getValue("items").jsonObject) }
            "null" -> v == JsonNull
            "boolean" -> v is JsonPrimitive && !v.isString && v.booleanOrNull != null
            "integer" -> v is JsonPrimitive && !v.isString &&
                v.longOrNull?.let { it in limit("minimum", 0)..limit("maximum", Long.MAX_VALUE) } == true
            "string" -> {
                if (v !is JsonPrimitive || !v.isString) return false
                val s = v.content
                s.codePointCount(0, s.length) in limit("minLength", 0)..limit("maxLength", Long.MAX_VALUE) &&
                    s.encodeToByteArray().size <= limit("x-maxUTF8Bytes", Long.MAX_VALUE) &&
                    (r["pattern"]?.let { Regex(it.jsonPrimitive.content).matches(s) } ?: true) &&
                    (r["format"] == null || runCatching { Instant.parse(s) }.isSuccess)
            }
            else -> false
        }
    }

    fun decode(raw: String, origin: String): JsonObject {
        require(raw.encodeToByteArray().size <= 65536)
        val f = JsonReader(raw.reader()).use { reader ->
            reader.strictness = Strictness.STRICT
            parse(reader, 0).jsonObject.also { require(reader.peek() == JsonToken.END_DOCUMENT) }
        }
        require(matchesObject(f, schema))
        val type = f.string("type")
        val branch = branches.getValue(type)
        require(branch.string("x-direction") in setOf(origin, "both") && matchesObject(f, branch))
        require((f["sessionId"] == JsonNull) == (f["epochId"] == JsonNull))
        val p = f.getValue("payload").jsonObject
        if (type == "auth.ok" || type == "pair.accepted") require(p["hostId"] == f["senderId"])
        if (type == "auth.ok") {
            require(p["effectiveMode"] in p.getValue("allowedModes").jsonArray)
            require(p.number("heartbeatMs") in 1 until p.number("leaseMs"))
        }
        if (type == "error") {
            val retry = p.string("code") in setOf("unavailable", "rateLimited")
            require(p["retryable"] == JsonPrimitive(retry) && (retry || "retryAfterMs" !in p))
        }
        if (type in setOf("snapshot.page", "state.delta")) {
            val keys = mutableSetOf<Pair<JsonElement?, JsonElement?>>()
            for (field in listOf("records", "upserts", "deletes")) {
                for (entry in p[field]?.jsonArray.orEmpty()) {
                    val record = entry.jsonObject
                    require(keys.add(record["kind"] to record["id"]))
                    if (record.string("kind") == "cameraState" && "state" in record) {
                        val bound = record["switcherId"] != JsonNull
                        val state = record.string("state")
                        require(bound == (record["inputId"] != JsonNull))
                        require(state == "unknown" || (state == "messagingOnly") == !bound)
                    }
                }
            }
        }
        return f
    }
}
