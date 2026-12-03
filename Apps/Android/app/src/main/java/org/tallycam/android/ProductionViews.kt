package org.tallycam.android

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.serialization.json.*

internal fun JsonObject.label(): String = this["fields"]?.jsonObject?.get("name")?.jsonPrimitive?.content
    ?: this["name"]?.jsonPrimitive?.content ?: string("id").take(8)
private fun Screen.rows(kind: String) = records.values.filter { it.string("kind") == kind }.sortedBy { it.label() }

@Composable
private fun Choice(label: String, options: List<Pair<String, String>>, selected: String, choose: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        OutlinedButton(onClick = { open = true }, enabled = options.isNotEmpty()) {
            Text(label + " · " + (options.find { it.first == selected }?.second ?: "Select"))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (id, name) -> DropdownMenuItem(text = { Text(name) }, onClick = { choose(id); open = false }) }
        }
    }
}

@Composable
internal fun Inbox(state: Screen, session: Session) {
    if (state.inbox.isEmpty()) return
    Text("Camera Talkback", style = MaterialTheme.typography.titleLarge)
    for (item in state.inbox) key(item.getValue("offer").jsonObject.string("messageId")) {
        val offer = item.getValue("offer").jsonObject
        val mid = offer.string("messageId")
        var expanded by remember { mutableStateOf(false) }
        var reply by remember { mutableStateOf("") }
        Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = { expanded = !expanded; if (expanded) session.mark(mid, "seen") }) {
                    Text(if (expanded) "Close message" else "Read message · " + item.string("state"))
                }
                if (expanded) {
                    Text(offer.string("text"), style = MaterialTheme.typography.titleLarge)
                    Row {
                        TextButton(enabled = item.string("state") != "acknowledged",
                            onClick = { session.mark(mid, "acknowledged") }) { Text("Acknowledge") }
                        TextButton(onClick = { session.reply(mid, "Copy that") }) { Text("Copy that") }
                    }
                    OutlinedTextField(reply, { reply = it }, label = { Text("Custom reply") })
                    Button(onClick = { session.reply(mid, reply.trim()); reply = "" },
                        enabled = validBody(reply)) { Text("Send reply") }
                }
            }
        }
    }
}

@Composable
internal fun DirectorPanel(s: Screen, session: Session) {
    var section by remember { mutableStateOf("Cameras") }
    val cameras = s.rows("camera")
    val devices = s.rows("device")
    val switchers = s.rows("switcher")
    fun options(rows: List<JsonObject>) = rows.map { it.string("id") to it.label() }
    val cameraOptions = options(cameras)
    Choice("Director", listOf("Cameras", "Assignments", "Talkback", "Groups", "Presets", "Deliveries", "Diagnostics").map { it to it },
        section) { section = it }
    when (section) {
        "Cameras" -> {
            s.cameras.chunked(if (androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp >= 800) 2 else 1)
                .forEach { row -> Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    for ((name, tally) in row) Box(Modifier.weight(1f)) { TallyCard(name, tally) }
                } }
            var camera by remember { mutableStateOf("") }
            Choice("Edit camera", listOf("" to "New camera") + cameraOptions, camera) { camera = it }
            val record = s.records["camera/" + camera]
            key(camera, record?.number("version")) {
                val props = record?.get("fields")?.jsonObject
                val source = props?.get("source") as? JsonObject
                var name by remember { mutableStateOf(props?.string("name") ?: "") }
                var sid by remember { mutableStateOf(source?.string("switcherId") ?: "") }
                var input by remember { mutableStateOf(source?.string("inputId") ?: "") }
                OutlinedTextField(name, { name = it }, label = { Text("Camera name") }, singleLine = true)
                Choice("Switcher", listOf("" to "Messaging only") + options(switchers), sid) { sid = it }
                if (sid.isNotEmpty()) OutlinedTextField(input, { input = it }, label = { Text("Input ID") }, singleLine = true)
                Button(enabled = name.isNotBlank() && name.length <= 128 &&
                    (sid.isEmpty() || input.isNotBlank() && input.length <= 128),
                    onClick = {
                        session.write("camera", record?.string("id") ?: id(), record?.number("version") ?: 0, buildJsonObject {
                            put("name", name.trim())
                            put("source", if (sid.isEmpty()) JsonNull else fields("switcherId" to sid, "inputId" to input.trim()))
                        })
                        if (record == null) name = ""
                    }) { Text(if (record == null) "Add camera" else "Save camera") }
                if (record != null) RemoveResource("camera", record, session) { camera = "" }
            }
        }
        "Assignments" -> devices.forEach { device ->
            val deviceId = device.string("id")
            val a = s.records["assignment/" + deviceId]
            Text(device.label() + if (device["online"] == JsonPrimitive(true)) " · Online" else " · Offline")
            Choice("Camera", listOf("" to "Unassigned") + cameraOptions,
                a?.get("fields")?.jsonObject?.get("cameraId")?.jsonPrimitive?.contentOrNull ?: "") { camera ->
                session.write("assignment", deviceId, a?.number("version") ?: 0, buildJsonObject {
                    put("cameraId", camera.ifEmpty { null })
                })
            }
        }
        "Talkback" -> {
            var audience by remember { mutableStateOf("all") }
            var selected by remember(audience) { mutableStateOf("") }
            var targets by remember(audience) { mutableStateOf(emptySet<String>()) }
            var ttl by remember { mutableStateOf("") }
            var text by remember { mutableStateOf("") }
            var preset by remember { mutableStateOf("") }
            Choice("Send to", listOf("all" to "All cameras", "cameras" to "Camera", "devices" to "Device",
                "group" to "Camera group"), audience) { audience = it }
            if (audience == "group")
                Choice("Camera group", options(s.rows("group")), selected) { selected = it }
            if (audience in setOf("cameras", "devices")) {
                val choices = if (audience == "cameras") cameraOptions else options(devices)
                choices.forEach { (key, name) ->
                    Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                        Checkbox(checked = key in targets, onCheckedChange = { checked ->
                            targets = if (checked) targets + key else targets - key
                        })
                        Text(name)
                    }
                }
            }
            Choice("Expiry", listOf("" to "Session default", "30" to "30 seconds", "60" to "1 minute",
                "300" to "5 minutes"), ttl) { ttl = it }
            Choice("Message", listOf("" to "Custom text") + options(s.rows("preset")), preset) { preset = it }
            if (preset.isEmpty()) OutlinedTextField(text, { text = it }, label = { Text("Cue text") })
            Button(enabled = (audience == "all" || selected.isNotEmpty() || targets.isNotEmpty()) && (preset.isNotEmpty() || validBody(text)),
                onClick = {
                    val target = buildJsonObject {
                        put("kind", audience)
                        when (audience) {
                            "group" -> put("groupId", selected)
                            "cameras" -> put("cameraIds", buildJsonArray { targets.forEach { add(it) } })
                            "devices" -> put("deviceIds", buildJsonArray { targets.forEach { add(it) } })
                        }
                    }
                    session.cue(target, text.trim(), preset.ifEmpty { null }, ttl.toIntOrNull()); text = ""
                }) { Text("Send cue") }
        }
        "Groups", "Presets" -> key(section) { ResourceEditor(section == "Groups", s, session) }
        "Deliveries" -> {
            val rows = s.rows("delivery")
            if (rows.isEmpty()) Text("No deliveries in this session.")
            rows.forEach {
                val device = s.records["device/" + it.string("recipientId")]
                val mid = it.string("messageId")
                Text((s.outgoing[mid]?.string("text") ?: ("Cue " + mid.take(8))) + " · " + (device?.label() ?: "Device"))
                Text(it.string("state") + (it["failure"]?.jsonPrimitive?.contentOrNull?.let { reason -> " · " + reason } ?: ""))
            }
        }
        "Diagnostics" -> {
            Text(s.latency?.let { "Mac round trip · " + it + " ms" } ?: "Measuring Mac round trip")
            switchers.forEach { record ->
                val health = s.records["switcherHealth/" + record.string("id")]
                Text(record.label() + " · " + (health?.string("reason") ?: "Unknown"))
            }
            cameras.forEach { cam ->
                val src = cam.getValue("fields").jsonObject["source"] as? JsonObject
                Text(cam.label() + " · " + (src?.let {
                    (s.records["switcher/" + it.string("switcherId")]?.label() ?: "Switcher") + " / " + it.string("inputId")
                } ?: "Messaging only"))
            }
        }
    }
}

@Composable
private fun ResourceEditor(group: Boolean, s: Screen, session: Session) {
    val kind = if (group) "group" else "preset"
    val existing = s.rows(kind)
    var selected by remember { mutableStateOf("") }
    Choice("Edit " + kind, listOf("" to "New " + kind) + existing.map { it.string("id") to it.label() },
        selected) { selected = it }
    val record = s.records[kind + "/" + selected]
    key(selected, record?.number("version")) {
        val props = record?.get("fields")?.jsonObject
        var name by remember { mutableStateOf(props?.string("name") ?: "") }
        var body by remember { mutableStateOf(props?.get("text")?.jsonPrimitive?.content ?: "") }
        var members by remember { mutableStateOf(props?.get("cameraIds")?.jsonArray.orEmpty().toSet()) }
        OutlinedTextField(name, { name = it }, label = { Text(if (group) "Group name" else "Preset name") })
        if (group) {
            s.rows("camera").forEach { cam ->
                val cid = cam.getValue("id")
                Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                    Checkbox(checked = cid in members, onCheckedChange = { checked ->
                        members = if (checked) members + cid else members - cid
                    })
                    Text(cam.label())
                }
            }
        } else OutlinedTextField(body, { body = it }, label = { Text("Preset text") })
        Button(enabled = name.isNotBlank() && name.length <= 128 && (group || validBody(body)), onClick = {
            session.write(kind, record?.string("id") ?: id(), record?.number("version") ?: 0, buildJsonObject {
                put("name", name.trim())
                if (group) put("cameraIds", JsonArray(members.toList())) else put("text", body.trim())
            })
            if (record == null) { name = ""; body = ""; members = emptySet() }
        }) { Text("Save " + kind) }
        if (record != null) RemoveResource(kind, record, session) { selected = "" }
    }
}

@Composable
private fun RemoveResource(kind: String, record: JsonObject, session: Session, closed: () -> Unit) {
    var confirm by remember { mutableStateOf(false) }
    TextButton(onClick = { confirm = true }) { Text("Remove " + kind) }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false },
        title = { Text("Remove " + record.label() + "?") },
        confirmButton = { TextButton(onClick = {
            session.write(kind, record.string("id"), record.number("version"), null)
            confirm = false; closed()
        }) { Text("Remove") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } })
}
