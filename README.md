# TallyCam

TallyCam includes a Swift 6 session simulator and read-only adapters for vMix 28 main-bus selection and Blackmagic ATEM per-input tally. The adapter framework and vMix profile have passed synthetic fixture and loopback HTTP tests. [Stage 3 verification and compatibility limits](reports/Stage%203%20switcher%20verification.md) · [Stage 2 verification](reports/Stage%202%20verification.md) · [Wire contract](protocol/v1/README.md) · [Architecture and milestones](reports/TallyCam%20architecture%20review.md)

## Mac Director

Open `TallyCam.xcodeproj`, select **TallyCam Director** and run the macOS scheme. Under **Session Management**, select the production LAN address and start the session. In **Switcher Manager**, choose **Synthetic fixture** to rehearse with four rotating inputs, or choose **Blackmagic ATEM** and enter the switcher’s Ethernet IPv4 address, or configure a vMix 28 endpoint. In **Camera Manager**, map each camera to a switcher and input. Pair operators in **Device Manager** and assign them to cameras before sending Camera Talkback.

The Mac stores session data under `~/Library/Application Support/TallyCam/` and its TLS identity in the login Keychain. After an interruption, **Resume session** retains grants and queued messages and requests fresh switcher observations. **End session** closes outstanding deliveries and retains production configuration. [Stage 4 verification](reports/Stage%204%20verification.md)

## iPhone Operator

Run the **TallyCam Operator** scheme on an iPhone simulator or a signed iPhone running iOS 17 or later. In the Mac's **Device Manager**, create an Operator invitation. On iPhone, choose **Pair**, scan the QR on a supported device or paste the invitation, then choose **Pair with Director**. The Mac can now assign the operator to a camera. If the Mac's address changes, open **Connection**, find the Director or enter its LAN address and port, then reconnect.

The primary display shows the camera, input, tally state and connection health. Expand the tally for a full-screen view. Camera Talkback supports seen receipts, acknowledgements, quick replies and custom replies. [Stage 5 verification](reports/Stage%205%20verification.md)

## iPad Director and Operator

Build the **TallyCam Operator** scheme for iPad. Pair once using an invitation from the Mac. A Director grant exposes the **Camera Operator / Director** picker after authentication. Operator mode uses the assigned-camera view. Director mode monitors the fleet, edits cameras and device assignments, sends cues, tracks receipts and shows connection diagnostics. Role changes and revocation are managed on the Mac. [Stage 6 and 7 validation](reports/Apple%20system%20validation.md)

## Android phone and tablet

Open `Apps/Android` in Android Studio and run **app** on Android 10 (API 29) or newer. On the production Wi-Fi, scan or paste a Mac Device Manager invitation. Assign the device to a camera on the Mac. **Find paired Mac on LAN** locates its current address through DNS-SD and retains the original certificate pin.

**Operator** shows the assigned camera, input, connection and tally. Preview is green with one vibration. Program reads **LIVE** in red with two vibrations. Open **Full-screen tally** for a dedicated display. Read a Camera Talkback cue below the tally, acknowledge it or send a quick or custom reply. The encrypted local checkpoint restores cues and pending Talkback commands after reconnection.

**Director** appears on tablets with a Director grant. Monitor switchers and cameras, edit camera sources and device assignments, manage groups and presets, send cues to cameras, groups or devices, and inspect per-recipient delivery states. **Diagnostics** shows the Mac round-trip time and switcher health. Mode switching retains the pairing identity.

From `Apps/Android`, run `./gradlew assembleDebug testDebugUnitTest` for the APK and the shared frame and snapshot fixtures. For the Mac integration trial, install the debug and instrumentation APKs on a dedicated emulator. From the repo root, run `swift test --filter AndroidOperatorTests` with `ANDROID_HOME` set to your SDK and `TALLYCAM_ANDROID_EMULATOR` to its adb serial. Set `TALLYCAM_ANDROID_TABLET=1` for the tablet Director trial on a tablet profile. The trial uses a loopback Director, isolated identity and synthetic switcher. The separate `DiscoveryTest` instrumentation test requires a connected Wi-Fi network.

## Blackmagic ATEM

Run `swift run tallycam-switcher atem-status` to check the installed SDK/runtime. Use `atem-inspect IPv4` for a single observation, `atem-watch IPv4` for continuous tally and `atem-replay JSON` for offline fixtures. The adapter detects the model over the SDK connection and reads external-input tallies, including on the Mini Pro ISO when the installed SDK and firmware provide the required readbacks. Hardware qualification is pending. [ATEM setup, verification and limits](reports/Blackmagic%20ATEM%20Mini%20Pro.md)

## Inspect a switcher

Replay the included synthetic show offline:

```sh
swift run tallycam-switcher replay Tests/SwitcherTests/Fixtures/main.xml Tests/SwitcherTests/Fixtures/synthetic-profile.json
```

For an authorised vMix endpoint, `inspect http://HOST:PORT` performs one read and `watch http://HOST:PORT` streams updates until stopped. Both accept an optional local profile JSON file as the final argument. Omit it for inventory discovery with UNKNOWN tally. See the Stage 3 report before commissioning a real show.

## Run on the Mac

From this directory, run the conformance and session tests, the release-mode device trials, and the certificate tests:

```sh
swift test
swift run -c release tallycam-sim 8 16 32 64
scripts/test-wss.sh
```

The Swift package uses Apple frameworks and bundled resources with no external package dependencies. The certificate script needs macOS 15+ for memory-only identity import, and an OpenSSL 3 CLI on PATH. It creates ephemeral test credentials in a private temporary directory. The independent schema check runs with a Python environment containing jsonschema and date-time format support:

```sh
python3 scripts/check-schema.py
```

The simulator counts one director and the remaining operators in each trial. Its CSV timings measure local protocol processing and state application. Physical LAN and switcher qualification have separate milestones.
