package org.tallycam.android

import kotlinx.serialization.json.*
import java.time.Instant

/** One encrypted checkpoint atomically records an offer and the receipt awaiting transmission. */
internal class Talkback(private val store: PairingStore) {
    private var device = ""
    private var session = ""
    private var camera: String? = null
    var messages = linkedMapOf<String, JsonObject>()
        private set
    val outgoing = linkedMapOf<String, JsonObject>()
    val pending = linkedMapOf<String, JsonObject>()

    fun bind(deviceId: String, sessionId: String) {
        val saved = store.read("talkback")
        device = deviceId
        session = sessionId
        messages.clear()
        outgoing.clear()
        pending.clear()
        camera = null
        if (saved?.get("device") == JsonPrimitive(device) && saved["session"] == JsonPrimitive(session)) {
            camera = saved["camera"]?.jsonPrimitive?.contentOrNull
            saved.getValue("messages").jsonObject.forEach { (key, v) -> messages[key] = v.jsonObject }
            saved["outgoing"]?.jsonObject?.forEach { (key, v) -> outgoing[key] = v.jsonObject }
            saved.getValue("pending").jsonObject.forEach { (key, v) -> pending[key] = v.jsonObject }
        }
        val cutoff = Instant.now().minusSeconds(7 * 86400).toEpochMilli()
        messages.entries.removeAll { it.value.number("received") < cutoff }
        pending.entries.removeAll { it.value.number("created") < cutoff }
        outgoing.entries.removeAll { it.value.number("created") < cutoff }
        save()
    }

    fun assign(next: String?) {
        if (camera == next) return
        camera = next
        messages.clear()
        pending.entries.removeAll { it.value.string("type") in setOf("talk.receipt", "talk.reply") }
        save()
    }

    private fun save() = store.save(buildJsonObject {
        put("device", device); put("session", session); put("camera", camera)
        put("messages", JsonObject(messages)); put("pending", JsonObject(pending)); put("outgoing", JsonObject(outgoing))
    }, "talkback")

    fun queue(type: String, payload: JsonObject, displayText: String? = null): String {
        val request = id()
        if (type == "talk.send" || type == "talk.reply") {
            outgoing[payload.string("messageId")] = buildJsonObject {
                put("text", displayText ?: payload.string("text"))
                put("created", System.currentTimeMillis())
            }
        }
        pending[request] = buildJsonObject {
            put("type", type); put("payload", payload); put("created", System.currentTimeMillis())
        }
        save()
        return request
    }

    fun offer(p: JsonObject): Boolean {
        val expiry = p["expiresAt"]?.jsonPrimitive?.contentOrNull
        if (expiry != null && !Instant.parse(expiry).isAfter(Instant.now())) return false
        val mid = p.string("messageId")
        val old = messages[mid]
        if (old == null) messages[mid] = buildJsonObject {
            put("offer", p); put("state", "delivered"); put("received", System.currentTimeMillis())
        } else require(old["offer"] == p)
        receipt(mid, messages.getValue(mid).string("state"), repeat = true)
        return old == null
    }

    fun receipt(mid: String, state: String, repeat: Boolean = false) {
        val entry = messages[mid] ?: return
        val ranks = listOf("delivered", "seen", "acknowledged")
        if ((!repeat && entry.string("state") == state) || ranks.indexOf(state) < ranks.indexOf(entry.string("state"))) return
        messages[mid] = JsonObject(entry + fields("state" to state))
        val payload = fields("messageId" to mid, "state" to state)
        if (pending.values.none { it["payload"] == payload && it.string("type") == "talk.receipt" })
            queue("talk.receipt", payload)
        else save()
    }

    fun complete(key: String) {
        if (pending.remove(key) != null) save()
    }
}
