package org.tallycam.android

import kotlinx.serialization.json.*

internal fun JsonObject.string(key: String) = getValue(key).jsonPrimitive.content
internal fun JsonObject.number(key: String) = getValue(key).jsonPrimitive.long
internal fun JsonObject.list(key: String) = getValue(key).jsonArray.map { it.jsonObject }
internal fun fields(vararg values: Pair<String, String>) = buildJsonObject {
    values.forEach { (k, v) -> put(k, v) }
}

internal class Projection {
    var records: Map<String, JsonObject> = emptyMap()
        private set
    var ready = false
        private set
    private var stream = ""
    private var snapshot = ""
    private var total = 0L
    private var next = 0L
    private var sequence = 0L
    private val staging = mutableMapOf<String, JsonObject>()

    fun clear() {
        records = emptyMap()
        staging.clear()
        ready = false
        stream = ""
        snapshot = ""
        next = 0
        sequence = 0
    }

    private fun key(record: JsonObject) = record.string("kind") + "/" + record.string("id")

    fun apply(type: String, p: JsonObject) {
        try {
            when (type) {
                "snapshot.begin" -> {
                    clear()
                    stream = p.string("streamId")
                    snapshot = p.string("snapshotId")
                    total = p.number("totalPages")
                    require(total >= 0)
                }
                "snapshot.page", "snapshot.end" -> {
                    require(snapshot.isNotEmpty() && snapshot == p.string("snapshotId"))
                    require(stream == p.string("streamId") && total == p.number("totalPages"))
                    if (type == "snapshot.page") {
                        require(next < total && next == p.number("index"))
                        p.list("records").forEach { require(staging.put(key(it), it) == null) }
                        next++
                    } else {
                        require(next == total)
                        records = staging.toMap()
                        staging.clear()
                        ready = true
                        snapshot = ""
                    }
                }
                "state.delta" -> {
                    val seq = p.number("seq")
                    val prev = p.number("prevSeq")
                    require(ready && stream == p.string("streamId") && seq == prev + 1)
                    if (seq <= sequence) return
                    require(prev == sequence)
                    val changed = mutableSetOf<String>()
                    val updated = records.toMutableMap()
                    p.list("deletes").forEach { require(changed.add(key(it))); updated.remove(key(it)) }
                    p.list("upserts").forEach { require(changed.add(key(it))); updated[key(it)] = it }
                    records = updated
                    sequence = seq
                }
                else -> error("Unexpected projection frame")
            }
        } catch (e: Exception) {
            clear()
            throw e
        }
    }
}
