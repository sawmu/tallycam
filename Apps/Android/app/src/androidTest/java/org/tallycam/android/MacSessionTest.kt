package org.tallycam.android

import android.view.accessibility.AccessibilityNodeInfo
import android.graphics.BitmapFactory
import com.google.zxing.BinaryBitmap
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import androidx.activity.compose.setContent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import kotlinx.serialization.json.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class MacSessionTest {
    @Test fun pairAndRestoreWithLocalDirector() {
        val runner = InstrumentationRegistry.getInstrumentation()
        val raw = runner.targetContext.filesDir.resolve("trial-invitation.png")
        assumeTrue("Requires a dedicated Mac Director test invitation", raw.exists())
        val bitmap = BitmapFactory.decodeFile(raw.absolutePath)
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        val source = RGBLuminanceSource(bitmap.width, bitmap.height, pixels)
        val invitation = QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source))).text
        raw.delete()
        val store = PairingStore(runner.targetContext, "instrumentation-pairing")
        lateinit var client: Session
        fun main(action: () -> Unit) = runner.runOnMainSync(action)
        fun waitForCamera() {
            repeat(160) {
                val state = client.screen.value
                if (state.status == "Connected" && state.camera == "Android rehearsal" &&
                    state.tally in listOf("program", "preview", "standby")) return
                Thread.sleep(100)
            }
            assertTrue("Expected assigned camera, got " + client.screen.value, false)
        }
        fun until(description: String, condition: (Screen) -> Boolean) {
            repeat(100) {
                if (condition(client.screen.value)) return
                Thread.sleep(80)
            }
            throw AssertionError(description + " · " + client.screen.value)
        }
        val activity = ActivityScenario.launch(MainActivity::class.java)
        fun click(label: String) {
            val visible = mutableSetOf<String>()
            fun find(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
                if (node == null) return null
                val text = node.text?.toString() ?: node.contentDescription?.toString()
                if (!text.isNullOrBlank()) visible.add(text)
                if (text == label) return node
                for (i in 0 until node.childCount) find(node.getChild(i))?.let { return it }
                return null
            }
            repeat(60) {
                visible.clear()
                var node = find(runner.uiAutomation.rootInActiveWindow)
                while (node != null) {
                    if (node.isClickable && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return
                    node = node.parent
                }
                Thread.sleep(100)
            }
            throw AssertionError("Missing control: " + label + ". Visible controls: " + visible)
        }
        val grant = Json.parseToJsonElement(invitation).jsonObject
        val badPin = JsonObject(grant + fields("caSHA256" to "0".repeat(64)))
        assertTrue(runCatching { store.enroll(badPin.toString()) }.isFailure)
        val roots = java.security.KeyStore.getInstance("AndroidCAStore").apply { load(null) }
        val otherCA = roots.getCertificate(roots.aliases().nextElement()).encoded
        val otherPin = java.security.MessageDigest.getInstance("SHA-256").digest(otherCA)
            .joinToString("") { "%02x".format(it) }
        val untrusted = JsonObject(grant + fields("caSHA256" to otherPin,
            "caDER" to android.util.Base64.encodeToString(otherCA, android.util.Base64.NO_WRAP)))
        main { client = Session(runner.targetContext, store); client.pair(untrusted.toString()) }
        until("Reject unrelated TLS anchor") { it.status == "Could not verify the Mac’s identity" }
        main { client.forget(); client.pair(invitation) }
        activity.onActivity { it.setContent { Dashboard(client) } }
        try {
            waitForCamera()
            click("Full-screen tally")
            click("Exit full screen")
            until("Talkback offer") { it.inbox.size == 1 }
            val offer = client.screen.value.inbox.single().getValue("offer").jsonObject
            val mid = offer.string("messageId")
            assertTrue(offer.string("text") == "Hold camera")
            main { client.mark(mid, "seen"); client.mark(mid, "acknowledged"); client.reply(mid, "Holding camera") }
            until("Reply accepted") { it.feedback == "Confirmed by Director" }
            main { client.dispose(); client = Session(runner.targetContext, store); client.connect() }
            waitForCamera()
            assertTrue(client.screen.value.inbox.single().string("state") == "acknowledged")
            activity.onActivity { it.setContent { Dashboard(client) } }
            if (Json.parseToJsonElement(invitation).jsonObject.string("role") == "director") {
                click("Open Director view")
                until("Director snapshot") { it.mode == "director" && it.status == "Connected" }
                click("Director · Cameras")
                click("Diagnostics")
                val cid = id()
                val values = buildJsonObject { put("name", "Android B"); put("source", JsonNull) }
                main { client.write("camera", cid, 0, values) }
                until("Created camera") { "camera/" + cid in it.records }
                main { client.write("camera", cid, 0, values) }
                until("Stale write rejected") { it.feedback.contains("conflict") && it.status == "Connected" }
                main { client.cue(fields("kind" to "all"), "Tablet cue") }
                until("Second cue") { it.inbox.size == 2 }
                main { client.switchMode() }
                waitForCamera()
                assertTrue("camera/" + cid !in client.screen.value.records)
            } else { main { client.switchMode() }; assertTrue(client.screen.value.mode == "operator") }
            main { client.reply(mid, "Reconnection trial") }
            until("Invalidate live tally after interruption") { it.status != "Connected" && it.tally == "unknown" }
            waitForCamera()
            assertTrue(client.screen.value.inbox.any { it.getValue("offer").jsonObject.string("messageId") == mid })
        } finally {
            activity.close()
            main { client.forget(); client.dispose() }
        }
    }
}
