package org.tallycam.android

import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions

class MainActivity : ComponentActivity() {
    private lateinit var session: Session
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        session = Session(applicationContext)
        setContent { MaterialTheme(colorScheme = darkColorScheme(primary = Color(0xffb8d6ff))) {
            Surface(Modifier.fillMaxSize(), color = Color(0xff10151c)) { Dashboard(session) }
        } }
    }
    override fun onStart() { super.onStart(); session.connect() }
    override fun onStop() { session.stop(); super.onStop() }
    override fun onDestroy() { session.dispose(); super.onDestroy() }
}

@Composable
internal fun Dashboard(session: Session) {
    val state by session.screen.collectAsState()
    val tablet = LocalConfiguration.current.smallestScreenWidthDp >= 600
    var full by remember { mutableStateOf(false) }
    if (full && state.paired && state.mode == "operator") {
        androidx.activity.compose.BackHandler { full = false }
        Column(Modifier.fillMaxSize().safeDrawingPadding().padding(16.dp),
            verticalArrangement = Arrangement.Center) {
            TallyCard(state.camera ?: "Camera", state.tally, Modifier.weight(1f), full = true)
            Text(state.status)
            TextButton(onClick = { full = false }) { Text("Exit full screen") }
        }
        return
    }
    var crewName by rememberSaveable { mutableStateOf("") }
    var editingName by rememberSaveable { mutableStateOf(false) }
    var raw by remember { mutableStateOf("") }
    var paste by remember { mutableStateOf(false) }
    var forget by remember { mutableStateOf(false) }
    val scan = rememberLauncherForActivityResult(ScanContract()) { result ->
        result.contents?.let { session.pair(it, crewName) }
    }
    Box(Modifier.safeDrawingPadding().fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 720.dp).fillMaxWidth().verticalScroll(rememberScrollState())
            .padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("TallyCam", fontSize = 32.sp, fontWeight = FontWeight.Bold)
            Text(state.status, color = Color(0xffbdc8d7))
            if (!state.paired) {
                Spacer(Modifier.height(16.dp))
                Text("Join a production", style = MaterialTheme.typography.headlineMedium)
                Text("On the same Wi-Fi as the Mac, scan the invitation from TallyCam Director.")
                OutlinedTextField(crewName, { crewName = it }, label = { Text("Your name") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true)
                Button(enabled = validCrewName(crewName), onClick = {
                    scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        .setOrientationLocked(false).setBeepEnabled(false).setPrompt("Scan the Mac invitation"))
                }) { Text("Scan invitation") }
                TextButton(onClick = { paste = !paste }) { Text("Paste invitation instead") }
                if (paste) {
                    OutlinedTextField(raw, { raw = it }, label = { Text("Invitation from Mac") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true,
                        visualTransformation = PasswordVisualTransformation())
                    Button(enabled = raw.isNotBlank() && validCrewName(crewName), onClick = { session.pair(raw, crewName); raw = "" }) { Text("Connect") }
                }
            } else {
                if (state.displayName.isNotEmpty()) Text(state.displayName, style = MaterialTheme.typography.titleMedium)
                if (state.supportsRename && state.status == "Connected") {
                    TextButton(onClick = { crewName = state.displayName; editingName = true }) { Text("Edit name") }
                } else if (state.status == "Connected") {
                    Text("Update the Mac Director to rename an already paired device.")
                }
                if (tablet && state.directorAllowed) TextButton(onClick = session::switchMode) {
                    Text(if (state.mode == "operator") "Open Director view" else "Open Operator view")
                }
                if (state.mode == "director") {
                    if (state.directorAllowed && state.status == "Connected") DirectorPanel(state, session)
                } else {
                    TallyCard(state.camera ?: if (state.status == "Connected") "No camera assigned" else "Camera", state.tally)
                }
                if (state.mode == "operator") {
                    state.source?.let { Text("Input " + it) }
                    TextButton(onClick = { full = true }) { Text("Full-screen tally") }
                }
                Inbox(state, session)
                if (state.feedback.isNotEmpty()) Text(state.feedback)
                TextButton(onClick = session::findMac) { Text("Find paired Mac on LAN") }
                Row {
                    TextButton(onClick = session::connect) { Text("Reconnect") }
                    TextButton(onClick = { forget = true }) { Text("Forget Mac") }
                }
            }
        }
    }
    if (editingName) AlertDialog(onDismissRequest = { editingName = false },
        title = { Text("Crew name") },
        text = { OutlinedTextField(crewName, { crewName = it }, label = { Text("Your name") }, singleLine = true) },
        confirmButton = { TextButton(enabled = validCrewName(crewName) && state.status == "Connected", onClick = {
            session.rename(crewName); editingName = false
        }) { Text("Save name") } },
        dismissButton = { TextButton(onClick = { editingName = false }) { Text("Cancel") } })
    if (forget) AlertDialog(onDismissRequest = { forget = false }, title = { Text("Forget this Mac?") },
        text = { Text("You’ll need a new invitation to pair again.") },
        confirmButton = { TextButton(onClick = { session.forget(); forget = false }) { Text("Forget") } },
        dismissButton = { TextButton(onClick = { forget = false }) { Text("Cancel") } })
}

@Composable
internal fun TallyCard(name: String, state: String, modifier: Modifier = Modifier, full: Boolean = false) {
    val background = when (state) {
        "program" -> Color(0xffaa182a)
        "preview" -> Color(0xff08603c)
        "amber" -> Color(0xff715108)
        else -> Color(0xff28333f)
    }
    Column(modifier.fillMaxWidth().background(background, RoundedCornerShape(24.dp)).padding(24.dp),
        verticalArrangement = Arrangement.Center) {
        Text(name, color = Color.White, style = MaterialTheme.typography.titleLarge)
        Spacer(Modifier.height(24.dp))
        val label = when (state) { "program" -> "LIVE"; "messagingOnly" -> "TALKBACK ONLY"; else -> state.uppercase() }
        Text(label, fontSize = if (full) 56.sp else 42.sp,
            color = Color.White, fontWeight = FontWeight.Bold)
    }
}
