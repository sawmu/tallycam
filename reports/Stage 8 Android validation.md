# Stage 8 Android validation

The Kotlin/Compose app targets Android phones and tablets from API 29. The Mac remains the session authority. OkHttp connects to the paired Mac over TLS 1.3 using its pinned CA and host identity. Android NSD can locate a new LAN address. Android Keystore protects the encryption key for the pairing and Talkback checkpoints.

| Check | Evidence |
| --- | --- |
| Protocol compatibility | The Android unit suite exercised all 45 shared frame vectors and all 11 snapshot/delta transcript steps, including stale and incomplete projections. |
| Operator | A Pixel phone emulator decoded a Mac-generated invitation QR image, paired, received its assigned camera from a synthetic switcher, entered and exited full-screen tally, and sent a Talkback acknowledgement and reply. The Mac verified both. |
| Recovery | The instrumentation trial recreated the Android client and checked its saved acknowledgement. It also interrupted the Mac listener, checked for UNKNOWN tally and required an automatic reconnect with a fresh camera state. |
| Tablet permissions | A Pixel Tablet emulator opened Director diagnostics, created a camera, received a version conflict on a stale edit and sent a cue. Returning to Operator mode removed the other camera from its projection. |
| Trust and permissions | Integration checks rejected a mismatched invitation pin and a TLS connection using an unrelated CA. Denying camera access on the phone emulator still allowed the user to enter an invitation manually. |
| Discovery | Android instrumentation advertised a test service on virtual Wi-Fi, located the paired host ID through DNS-SD and resolved its port. The Mac pairing trials used an explicit loopback route. |

Both emulator profiles used the Android 16 Google APIs Play Store image. Physical camera capture, vibration feel, real-venue multicast, radio roaming and switcher hardware remain field checks. The physical Apple validation gate remains open. See the Android section of the repository README for build and test commands.
