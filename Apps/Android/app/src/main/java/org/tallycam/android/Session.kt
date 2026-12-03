package org.tallycam.android

import android.content.Context
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.json.*
import okhttp3.*
import okio.ByteString
import java.time.Instant
import java.time.format.DateTimeFormatterBuilder
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.random.Random

internal data class Screen(
    val displayName: String = "", val supportsRename: Boolean = false,
    val paired: Boolean = false, val status: String = "Pair with your Mac",
    val mode: String = "operator", val directorAllowed: Boolean = false,
    val cameras: List<Pair<String, String>> = emptyList(), val camera: String? = null,
    val tally: String = "unknown", val source: String? = null, val latency: Long? = null,
    val records: Map<String, JsonObject> = emptyMap(), val inbox: List<JsonObject> = emptyList(),
    val feedback: String = "", val outgoing: Map<String, JsonObject> = emptyMap()
)

internal class Session(private val context: Context, private val store: PairingStore = PairingStore(context)) {
    private val vibrator = context.getSystemService(Vibrator::class.java)
    val screen = MutableStateFlow(Screen())
    private val talk = Talkback(store)
    private val sent = mutableSetOf<String>()
    private var discovery: Job? = null
    private var pingAt = 0L
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var pair: JsonObject? = runCatching { store.read() }.getOrNull()
    private val view = Projection()
    private var generation = 0
    private var socket: WebSocket? = null
    private var http: OkHttpClient? = null
    private var timer: Job? = null
    private var retry: Job? = null
    private var healthySince = 0L
    private var attempt = 0
    private var session: String? = null
    private var epoch: String? = null
    private var phase = ""
    private var request = ""
    private var deadline = 0L
    private var nonce: String? = null
    private val timestamp = DateTimeFormatterBuilder().appendInstant(3).toFormatter()

    fun pair(raw: String, name: String = "Camera operator") {
        try {
            pair = store.enroll(raw, name)
            connect()
        } catch (_: Exception) {
            screen.value = Screen(status = "Check the invitation copied from your Mac.")
        }
    }

    fun rename(name: String) {
        if (!view.ready || !screen.value.supportsRename || !validCrewName(name)) return
        val rid = id()
        sent.add(rid)
        send("device.rename", fields("name" to name.trim()), rid)
    }

    fun findMac() {
        val grant = pair ?: return
        stop()
        screen.value = screen.value.copy(status = "Searching the local network")
        discovery = scope.launch {
            val route = discoverDirector(context, grant.string("hostId"))
            if (route == null) {
                screen.value = screen.value.copy(status = "Mac not found on this network")
                return@launch
            }
            val updated = JsonObject(grant + buildJsonObject {
                put("port", route.port); put("addresses", buildJsonArray { add(route.address) })
            })
            store.save(updated)
            pair = updated
            connect()
        }
    }

    fun forget() {
        stop()
        store.clear()
        pair = null
        screen.value = Screen()
    }

    fun switchMode() {
        val s = screen.value
        if (!s.directorAllowed) return
        screen.value = s.copy(mode = if (s.mode == "operator") "director" else "operator")
        connect()
    }

    fun stop() {
        generation++
        discovery?.cancel()
        sent.clear()
        healthySince = 0L
        timer?.cancel()
        retry?.cancel()
        socket?.cancel()
        socket = null
        http?.connectionPool?.evictAll()
        http?.dispatcher?.executorService?.shutdown()
        http = null
        session = null
        epoch = null
        nonce = null
        view.clear()
        screen.value = Screen(displayName = pair?.get("displayName")?.jsonPrimitive?.content.orEmpty(), paired = pair != null, mode = screen.value.mode,
            status = if (pair == null) "Pair with your Mac" else "Disconnected")
    }

    fun dispose() { stop(); scope.cancel() }

    private fun failed(status: String, transient: Boolean, retryAfter: Long = 0) {
        stop()
        screen.value = screen.value.copy(status = status)
        if (transient) retry = scope.launch {
            delay(maxOf(retryAfter, Random.nextLong(250, minOf(30_000L, 500L shl attempt.coerceAtMost(6)))))
            attempt++
            connect()
        }
    }

    fun connect() {
        stop()
        val p = pair ?: return
        val token = generation
        fun dispatch(action: () -> Unit) {
            scope.launch {
                if (generation == token) {
                    try { action() } catch (_: Exception) { failed("Invalid session data", false) }
                }
            }
        }
        phase = "opening"
        screen.value = screen.value.copy(status = "Connecting")
        deadline = SystemClock.elapsedRealtime() + 10_000
        try {
            val client = transport(p)
            http = client
            val url = "wss://" + p.string("dnsName") + ":" + p.number("port") + "/v1"
            val handshake = Request.Builder().url(url).header("Sec-WebSocket-Protocol", "tallycam.v1").build()
            socket = client.newWebSocket(handshake, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) = dispatch {
                    require(response.header("Sec-WebSocket-Protocol") == "tallycam.v1")
                    require(response.header("Sec-WebSocket-Extensions") == null)
                    if ("inviteId" in p) {
                        phase = "claim"
                        request = send("pair.claim", fields("inviteId" to p.string("inviteId"),
                            "inviteSecret" to p.string("inviteSecret"), "credential" to p.string("credential"),
                            "deviceName" to (p["displayName"]?.jsonPrimitive?.content ?: "Camera operator")))
                    } else authenticate()
                }
                override fun onMessage(webSocket: WebSocket, text: String) = dispatch { receive(text) }
                override fun onMessage(webSocket: WebSocket, bytes: ByteString) = dispatch { failed("Invalid binary frame", false) }
                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) = dispatch { failed("Disconnected · reconnecting", true) }
                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = dispatch {
                    val causes = generateSequence(t) { it.cause }
                    if (causes.any { it is java.security.cert.CertificateNotYetValidException })
                        failed("Check the device clock · certificate not yet valid", true)
                    else if (t is SSLPeerUnverifiedException || t is SSLHandshakeException) failed("Could not verify the Mac’s identity", false)
                    else failed("Mac unreachable · reconnecting", true)
                }
            })
            timer = scope.launch {
                while (isActive) {
                    delay(1000)
                    if (SystemClock.elapsedRealtime() >= deadline) {
                        failed("Signal lost · reconnecting", true)
                        return@launch
                    }
                    if (view.ready) {
                        if (SystemClock.elapsedRealtime() - healthySince >= 10_000) attempt = 0
                        val ping = nonce ?: id().also { nonce = it; pingAt = SystemClock.elapsedRealtime() }
                        send("heartbeat.ping", fields("nonce" to ping))
                    }
                }
            }
        } catch (_: Exception) { failed("Check the saved invitation", false) }
    }

    private fun send(type: String, data: JsonObject, rid: String = id()): String {
        val frame = buildJsonObject {
            put("v", 1); put("type", type); put("id", rid); put("senderId", pair!!.string("device"))
            put("sessionId", session); put("epochId", epoch); put("ts", timestamp.format(Instant.now()))
            put("payload", data)
        }
        val raw = frame.toString()
        Wire.decode(raw, "client")
        socket?.send(raw)
        return rid
    }

    private fun authenticate() {
        phase = "auth"
        request = send("auth.open", fields("credential" to pair!!.string("credential"),
            "requestedMode" to screen.value.mode))
    }

    private fun receive(text: String) {
        require(text.encodeToByteArray().size <= 65536)
        val f = Wire.decode(text, "server")
        val grant = pair!!
        require(f.number("v") == 1L && f.string("senderId") == grant.string("hostId"))
        val p = f.getValue("payload").jsonObject
        val type = f.string("type")
        if (type == "error") {
            val code = p.string("code")
            val rid = p.string("requestId")
            if (phase == "session" && rid in sent && f.string("sessionId") == session && f.string("epochId") == epoch) {
                if (p["retryable"] == JsonPrimitive(true)) {
                    failed("Director busy · reconnecting", true, p["retryAfterMs"]?.jsonPrimitive?.long ?: 0)
                } else {
                    sent.remove(rid)
                    talk.complete(rid)
                    screen.value = screen.value.copy(feedback = "Action declined · " + code)
                }
                return
            }
            if (phase == "claim" && p.string("requestId") == request && code == "unauthenticated") {
                authenticate()
            } else if (phase == "auth" && screen.value.mode == "director" && code == "forbidden") {
                screen.value = screen.value.copy(mode = "operator")
                connect()
            } else failed("Director · " + code, code in listOf("unavailable", "rateLimited", "staleEpoch"),
                p["retryAfterMs"]?.jsonPrimitive?.long ?: 0)
            return
        }
        if (phase in listOf("claim", "auth")) {
            require(f["sessionId"] == JsonNull && f["epochId"] == JsonNull && p.string("requestId") == request)
            require(p.string("hostId") == grant.string("hostId"))
            if (phase == "claim") {
                require(type == "pair.accepted")
                authenticate()
            } else {
                require(type == "auth.ok" && p.string("effectiveMode") == screen.value.mode)
                val modes = p.getValue("allowedModes").jsonArray.map { it.jsonPrimitive.content }
                require(screen.value.mode in modes)
                session = p.string("sessionId")
                epoch = p.string("epochId")
                talk.bind(grant.string("device"), session!!)
                if ("inviteId" in grant) {
                    pair = JsonObject(grant - "inviteId" - "inviteSecret").also(store::save)
                }
                screen.value = screen.value.copy(status = "Synchronising", directorAllowed = "director" in modes,
                    supportsRename = JsonPrimitive("device.rename") in p.getValue("features").jsonArray)
                phase = "session"
                send("sync.request", buildJsonObject { })
            }
            return
        }
        require(phase == "session" && f.string("sessionId") == session && f.string("epochId") == epoch)
        when (type) {
            "heartbeat.ping" -> send("heartbeat.pong", fields("nonce" to p.string("nonce")))
            "heartbeat.pong" -> if (nonce != null && p.string("nonce") == nonce) {
                nonce = null
                screen.value = screen.value.copy(latency = SystemClock.elapsedRealtime() - pingAt)
                if (view.ready) deadline = SystemClock.elapsedRealtime() + 3000
            }
            "snapshot.begin", "snapshot.page", "snapshot.end", "state.delta" -> {
                try { view.apply(type, p) } catch (_: Exception) {
                    failed("Resynchronising", true)
                    return
                }
                if (type.startsWith("snapshot.")) deadline = SystemClock.elapsedRealtime() + 3000
                updateScreen()
            }
            "talk.offer" -> {
                require(view.ready)
                if (talk.offer(p)) vibrator.vibrate(VibrationEffect.createOneShot(180, VibrationEffect.DEFAULT_AMPLITUDE))
                updateScreen()
            }
            "command.result" -> {
                val rid = p.string("requestId")
                val typeSent = talk.pending[rid]?.string("type")
                sent.remove(rid)
                talk.complete(rid)
                if (typeSent != null && typeSent != "talk.receipt")
                    screen.value = screen.value.copy(feedback = "Confirmed by Director")
            }
            else -> error("Unexpected host frame")
        }
    }

    private fun updateScreen() {
        val records = view.records
        val cam = records["assignment/" + pair!!.string("device")]?.get("fields")?.jsonObject
            ?.get("cameraId")?.jsonPrimitive?.contentOrNull
        fun name(key: String) = records["camera/" + key]?.get("fields")?.jsonObject?.string("name")
        fun tally(key: String?) = records["cameraState/" + key]?.string("state") ?: "unknown"
        if (view.ready) talk.assign(cam)
        val grant = pair!!
        val crewName = records["device/" + grant.string("device")]?.string("name")
        if (view.ready && crewName != null && grant["displayName"] != JsonPrimitive(crewName)) {
            pair = JsonObject(grant + fields("displayName" to crewName)).also(store::save)
        }
        val previous = screen.value
        val state = tally(cam)
        if (state != previous.tally && previous.mode == "operator") {
            when (state) {
                "program" -> vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 120, 110, 120), -1))
                "preview" -> vibrator.vibrate(VibrationEffect.createOneShot(120, VibrationEffect.DEFAULT_AMPLITUDE))
            }
        }
        if (view.ready && healthySince == 0L) healthySince = SystemClock.elapsedRealtime()
        screen.value = previous.copy(displayName = crewName ?: previous.displayName, status = if (view.ready) "Connected" else "Synchronising",
            camera = cam?.let(::name), tally = state, records = records, outgoing = talk.outgoing.toMap(),
            source = records["cameraState/" + cam]?.get("inputId")?.jsonPrimitive?.contentOrNull,
            inbox = if (view.ready) talk.messages.values.toList().asReversed() else emptyList(),
            cameras = records.values.filter { it.string("kind") == "camera" }
                .map { (name(it.string("id")) ?: "Camera") to tally(it.string("id")) }.sortedBy { it.first })
        flush()
    }

    private fun flush() {
        if (!view.ready) return
        for ((rid, command) in talk.pending) {
            val type = command.string("type")
            if (type in setOf("resource.write", "talk.send") && screen.value.mode != "director") continue
            if (sent.add(rid)) send(type, command.getValue("payload").jsonObject, rid)
        }
    }

    fun mark(mid: String, state: String) {
        if (!view.ready || state !in setOf("seen", "acknowledged")) return
        talk.receipt(mid, state)
        updateScreen()
    }

    fun reply(mid: String, text: String) {
        if (!view.ready || mid !in talk.messages || !validBody(text)) return
        talk.queue("talk.reply", fields("parentMessageId" to mid, "messageId" to id(), "text" to text))
        flush()
    }

    fun cue(target: JsonObject, text: String, preset: String? = null, ttlSeconds: Int? = null) {
        if (!directorReady() || (preset == null && !validBody(text))) return
        talk.queue("talk.send", buildJsonObject {
            put("target", target); put("messageId", id())
            ttlSeconds?.let { put("ttlSeconds", it) }
            if (preset == null) put("text", text) else put("presetId", preset)
        }, preset?.let { view.records["preset/" + it]?.get("fields")?.jsonObject?.string("text") ?: "Preset" })
        flush()
    }

    fun write(kind: String, resource: String, version: Long, values: JsonObject?) {
        if (!directorReady()) return
        val op = if (values == null) "delete" else if (version == 0L) "create" else "update"
        talk.queue("resource.write", buildJsonObject {
            put("kind", kind); put("resourceId", resource); put("operation", op); put("expectedVersion", version)
            if (values != null) put("fields", values)
        })
        flush()
    }

    private fun directorReady() = view.ready && screen.value.mode == "director" && screen.value.directorAllowed
}

internal fun validBody(text: String) = text.isNotBlank() && text.encodeToByteArray().size <= 2048
